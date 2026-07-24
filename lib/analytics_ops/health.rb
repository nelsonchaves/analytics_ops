# frozen_string_literal: true

require "bigdecimal"

module AnalyticsOps
  # Deterministic, read-only analytics quality checks.
  module Health
    DEFAULTS = Canonical.deep_freeze(
      "expected_events" => [],
      "minimum_sessions" => 1,
      "traffic_drop_percent" => 50.0,
      "key_event_drop_percent" => 50.0,
      "unassigned_percent" => 20.0,
      "not_set_percent" => 20.0
    )

    module_function

    def validate_date_ranges!(value)
      valid = value.is_a?(Array) &&
              value.length == 2 &&
              value.all? { |range| range.is_a?(Hash) && range.keys.all?(String) } &&
              value.map { |range| range["name"] } == %w[current previous]
      return value if valid

      raise InvalidRequestError, "Health requires current and previous comparison date ranges"
    end

    # One deterministic analytics health observation.
    class Finding < Resources::Value
      fields :severity, :code, :message, :actual, :expected
    end

    # Immutable health summary and findings for one profile.
    class Result
      attr_reader :profile, :property_id, :date_ranges, :findings, :summary

      def initialize(profile:, property_id:, date_ranges:, findings:, summary:)
        @profile = Canonical.immutable(profile)
        @property_id = Canonical.immutable(property_id)
        @date_ranges = Canonical.immutable(date_ranges)
        @findings = findings.dup.freeze
        @summary = Canonical.immutable(summary)
        freeze
      end

      def healthy?
        findings.none? { |finding| %w[warning error].include?(finding.severity) }
      end

      def to_h
        {
          "healthy" => healthy?,
          "profile" => profile,
          "property_id" => property_id,
          "date_ranges" => date_ranges,
          "summary" => summary,
          "findings" => findings.map(&:to_h)
        }
      end
    end

    # Internal report definitions used to calculate health.
    module Definitions
      module_function

      def for(date_ranges)
        [
          Reports::Definition.new(
            name: "health_totals",
            kind: "standard",
            dimensions: [],
            metrics: %w[activeUsers sessions keyEvents],
            date_ranges:,
            limit: 2
          ),
          Reports::Definition.new(
            name: "health_acquisition",
            kind: "standard",
            dimensions: ["sessionDefaultChannelGroup"],
            metrics: ["sessions"],
            date_ranges:,
            limit: 250
          ),
          Reports::Definition.new(
            name: "health_events",
            kind: "standard",
            dimensions: ["eventName"],
            metrics: ["eventCount"],
            date_ranges:,
            limit: 10_000
          )
        ].freeze
      end
    end

    # Evaluates bounded report results and configuration drift.
    class Runner
      def initialize(desired_state:, reports:, plan:, date_ranges:)
        @desired_state = desired_state
        @reports = reports
        @plan = plan
        @date_ranges = date_ranges
        @settings = DEFAULTS.merge(desired_state.health || {})
      end

      def call
        validate_inputs!
        findings = []
        totals = period_totals
        findings.concat(traffic_findings(totals))
        findings.concat(acquisition_findings(totals))
        findings.concat(expected_event_findings)
        findings.concat(metadata_findings)
        findings.concat(drift_findings)
        if findings.empty?
          findings << Finding.new(
            severity: "ok",
            code: "checks_passed",
            message: "No configured analytics health problem was detected",
            actual: nil,
            expected: nil
          )
        end

        Result.new(
          profile: @desired_state.profile,
          property_id: @desired_state.property_id,
          date_ranges: @date_ranges,
          findings:,
          summary: {
            "current" => totals.fetch("current"),
            "previous" => totals.fetch("previous")
          }
        )
      end

      private

      def validate_inputs!
        Health.validate_date_ranges!(@date_ranges)
        expected_names = %w[health_totals health_acquisition health_events]
        unless @reports.is_a?(Array) && @reports.map(&:name) == expected_names
          raise RemoteError, "Health reports returned an unexpected shape"
        end
        raise RemoteError, "Health audit requires a plan" unless @plan.is_a?(Plan)
      end

      def period_totals
        rows = report("health_totals").rows
        indexed = rows.to_h { |row| [row.fetch("dateRange", "current"), row] }
        zero = { "activeUsers" => "0", "sessions" => "0", "keyEvents" => "0" }
        {
          "current" => zero.merge(indexed.fetch("current", {})),
          "previous" => zero.merge(indexed.fetch("previous", {}))
        }
      end

      def traffic_findings(totals)
        current = totals.fetch("current")
        previous = totals.fetch("previous")
        findings = []
        sessions = number(current.fetch("sessions"))
        if sessions < @settings.fetch("minimum_sessions")
          findings << finding(
            "warning", "low_traffic", "Traffic is below the configured minimum",
            sessions, "at least #{@settings.fetch("minimum_sessions")} sessions"
          )
        end
        findings.concat(drop_finding("traffic", sessions, number(previous.fetch("sessions")),
                                     @settings.fetch("traffic_drop_percent")))
        findings.concat(drop_finding("key_events", number(current.fetch("keyEvents")),
                                     number(previous.fetch("keyEvents")),
                                     @settings.fetch("key_event_drop_percent")))
        findings
      end

      def drop_finding(name, current, previous, threshold)
        return [] unless previous.positive?

        drop = ((previous - current) / previous) * 100
        return [] unless drop.positive?
        return [] if drop < threshold

        [finding(
          "warning",
          "#{name}_drop",
          "#{name.tr("_", " ").capitalize} fell compared with the preceding period",
          "#{rounded(drop)}% drop",
          "less than #{rounded(threshold)}% drop"
        )]
      end

      def acquisition_findings(totals)
        total = number(totals.fetch("current").fetch("sessions"))
        return [] unless total.positive?

        current_rows = report("health_acquisition").rows.select do |row|
          row.fetch("dateRange", "current") == "current"
        end
        {
          "unassigned" => ["Unassigned", @settings.fetch("unassigned_percent")],
          "not_set" => ["(not set)", @settings.fetch("not_set_percent")]
        }.filter_map do |code, (label, threshold)|
          matching_rows = current_rows.select { |row| row.fetch("sessionDefaultChannelGroup") == label }
          sessions = matching_rows.sum { |row| number(row.fetch("sessions")) }
          percent = (sessions / total) * 100
          next unless percent.positive?
          next if percent < threshold

          finding(
            "warning",
            "high_#{code}",
            "#{label} traffic is above the configured threshold",
            "#{rounded(percent)}%",
            "less than #{rounded(threshold)}%"
          )
        end
      end

      def expected_event_findings
        observed_rows = report("health_events").rows.select do |row|
          row.fetch("dateRange", "current") == "current" && number(row.fetch("eventCount")).positive?
        end
        observed = observed_rows.map { |row| row.fetch("eventName") }
        @settings.fetch("expected_events").filter_map do |name|
          next if observed.include?(name)

          finding(
            "warning", "missing_expected_event", "An expected event did not appear in the current period",
            "not observed: #{name}", "event #{name}"
          )
        end
      end

      def metadata_findings
        findings = @reports.flat_map { |result| report_metadata_findings(result) }
        findings.uniq { |item| [item.code, item.actual] }
      end

      def report_metadata_findings(result)
        findings = threshold_findings(result)
        tokens = (result.metadata["property_quota"] || {})["tokens_per_day"]
        findings.concat(quota_findings(tokens))
      end

      def threshold_findings(result)
        findings = []
        if result.metadata["subject_to_thresholding"]
          findings << finding(
            "warning", "thresholded_data", "Google reports that privacy thresholding affected this result",
            result.name, "unthresholded result"
          )
        end
        unless Array(result.metadata["sampling"]).empty?
          findings << finding(
            "warning", "sampled_data", "Google reports that sampling affected this result",
            result.name, "unsampled result"
          )
        end
        findings
      end

      def quota_findings(tokens)
        return [] unless tokens

        total = tokens.fetch("consumed") + tokens.fetch("remaining")
        return [] unless total.positive? && tokens.fetch("remaining").fdiv(total) < 0.1

        [finding(
          "warning", "low_daily_quota", "Fewer than 10% of daily Data API tokens remain",
          tokens.fetch("remaining"), "at least 10% remaining"
        )]
      end

      def drift_findings
        return [] unless @plan.drift?

        [finding(
          "warning",
          "configuration_drift",
          "Managed GA4 configuration differs from the saved configuration",
          "#{@plan.changes.length} changes and #{@plan.findings.length} findings",
          "no drift"
        )]
      end

      def report(name)
        @reports.find { |value| value.name == name } ||
          raise(RemoteError, "Missing health report #{name}")
      end

      def number(value)
        return BigDecimal(value) if value.is_a?(String) && value.match?(/\A-?\d+(?:\.\d+)?\z/)

        raise RemoteError, "Health report contained a nonnumeric metric"
      rescue ArgumentError
        raise RemoteError, "Health report contained a nonnumeric metric"
      end

      def rounded(value)
        format("%.1f", value)
      end

      def finding(severity, code, message, actual, expected)
        Finding.new(severity:, code:, message:, actual: actual&.to_s, expected: expected&.to_s)
      end
    end
  end
end
