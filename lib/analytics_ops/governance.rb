# frozen_string_literal: true

module AnalyticsOps
  # Read-only inspection of broader, mostly alpha Admin API capabilities.
  module Governance
    # Normalized read-only settings for one GA4 web stream.
    class StreamSettings < Resources::Value
      fields :stream_id, :stream_name, :enhanced_measurement, :data_redaction
    end

    # Immutable snapshot of experimental governance resources for one property.
    class Snapshot
      MAX_RESOURCES = 10_000

      attr_reader :property_id, :stream_settings, :reporting_identity, :attribution,
                  :channel_groups, :calculated_metrics, :event_create_rules,
                  :event_edit_rules, :bigquery_links

      def initialize(property_id:, stream_settings:, reporting_identity:, attribution:,
                     channel_groups:, calculated_metrics:, event_create_rules:,
                     event_edit_rules:, bigquery_links:)
        validate_property_id!(property_id)
        validate_streams!(property_id, stream_settings)
        validate_resources!(
          reporting_identity,
          attribution,
          channel_groups,
          calculated_metrics,
          event_create_rules,
          event_edit_rules,
          bigquery_links
        )

        @property_id = property_id.dup.freeze
        @stream_settings = stream_settings.dup.freeze
        @reporting_identity = Canonical.immutable(reporting_identity)
        @attribution = Canonical.immutable(attribution)
        @channel_groups = Canonical.immutable(channel_groups)
        @calculated_metrics = Canonical.immutable(calculated_metrics)
        @event_create_rules = Canonical.immutable(event_create_rules)
        @event_edit_rules = Canonical.immutable(event_edit_rules)
        @bigquery_links = Canonical.immutable(bigquery_links)
        freeze
      end

      def to_h
        {
          "property_id" => property_id,
          "stream_settings" => stream_settings.map(&:to_h),
          "reporting_identity" => reporting_identity,
          "attribution" => attribution,
          "channel_groups" => channel_groups,
          "calculated_metrics" => calculated_metrics,
          "event_create_rules" => event_create_rules,
          "event_edit_rules" => event_edit_rules,
          "bigquery_links" => bigquery_links
        }
      end

      private

      def validate_property_id!(value)
        return if value.is_a?(String) && value.match?(/\A\d{1,50}\z/)

        raise RemoteError, "Governance property ID is invalid"
      end

      def validate_streams!(property_id, streams)
        unless streams.is_a?(Array) && streams.all?(StreamSettings)
          raise RemoteError, "Governance stream settings are invalid"
        end

        streams.each do |stream|
          expected = "properties/#{property_id}/dataStreams/#{stream.stream_id}"
          valid = stream.stream_id.is_a?(String) &&
                  stream.stream_id.match?(/\A\d{1,50}\z/) &&
                  stream.stream_name == expected &&
                  stream.enhanced_measurement.is_a?(Hash) &&
                  stream.data_redaction.is_a?(Hash)
          raise RemoteError, "Governance stream belongs to a different property" unless valid
        end
      end

      def validate_resources!(identity, attribution, *collections)
        valid = identity.is_a?(Hash) &&
                attribution.is_a?(Hash) &&
                collections.all? do |collection|
                  collection.is_a?(Array) &&
                    collection.length <= MAX_RESOURCES &&
                    collection.all?(Hash)
                end
        raise RemoteError, "Governance snapshot collections are invalid" unless valid
      end
    end

    # One deterministic governance mismatch.
    class Finding < Resources::Value
      fields :severity, :code, :resource, :message
    end

    # Governance snapshot paired with its configured findings.
    class Result
      attr_reader :snapshot, :findings

      def initialize(snapshot:, findings:)
        raise ArgumentError, "snapshot must be a governance snapshot" unless snapshot.is_a?(Snapshot)
        unless findings.is_a?(Array) && findings.all?(Finding)
          raise ArgumentError,
                "findings must be governance findings"
        end

        @snapshot = snapshot
        @findings = findings.dup.freeze
        freeze
      end

      def compliant?
        findings.empty?
      end

      def to_h
        {
          "experimental" => true,
          "compliant" => compliant?,
          "snapshot" => snapshot.to_h,
          "findings" => findings.map(&:to_h)
        }
      end
    end

    # Bounded, deidentified Admin API change-history result.
    class ChangeHistory
      EVENT_KEYS = %w[actor_type change_time changes changes_filtered id].freeze
      CHANGE_KEYS = %w[action resource].freeze
      MAX_EVENTS = 200
      MAX_CHANGES = 1_000

      attr_reader :property_id, :events

      def initialize(property_id:, events:)
        unless property_id.is_a?(String) && property_id.match?(/\A\d{1,50}\z/) &&
               events.is_a?(Array) && events.length <= MAX_EVENTS && events.all? { |event| valid_event?(event) }
          raise RemoteError, "Change history is invalid"
        end

        @property_id = property_id.dup.freeze
        @events = Canonical.immutable(events)
        freeze
      end

      def to_h
        { "experimental" => true, "property_id" => property_id, "events" => events }
      end

      private

      def valid_event?(event)
        event.is_a?(Hash) &&
          event.keys.all?(String) &&
          event.keys.sort == EVENT_KEYS &&
          printable?(event["id"], 256) &&
          printable?(event["change_time"], 128) &&
          printable?(event["actor_type"], 128) &&
          [true, false].include?(event["changes_filtered"]) &&
          valid_changes?(event["changes"])
      end

      def valid_changes?(changes)
        changes.is_a?(Array) &&
          changes.length <= MAX_CHANGES &&
          changes.all? do |change|
            change.is_a?(Hash) &&
              change.keys.all?(String) &&
              change.keys.sort == CHANGE_KEYS &&
              printable?(change["resource"], 1_024) &&
              printable?(change["action"], 128)
          end
      end

      def printable?(value, maximum)
        value.is_a?(String) &&
          value.length.between?(1, maximum) &&
          value.valid_encoding? &&
          !value.match?(/[\u0000-\u001f\u007f]/)
      end
    end

    # Bounded aggregate report of Data API quota usage.
    class AccessReport
      attr_reader :property_id, :dimension_headers, :metric_headers, :rows, :row_count, :quota

      def initialize(property_id:, dimension_headers:, metric_headers:, rows:, row_count:, quota:)
        validate_property_id!(property_id)
        headers = validate_headers!(dimension_headers, metric_headers)
        validate_rows!(rows, headers)
        validate_summary!(rows, row_count, quota)

        @property_id = property_id.dup.freeze
        @dimension_headers = Canonical.immutable(dimension_headers)
        @metric_headers = Canonical.immutable(metric_headers)
        @rows = Canonical.immutable(rows)
        @row_count = row_count
        @quota = Canonical.immutable(quota)
        freeze
      end

      def to_h
        {
          "experimental" => true,
          "property_id" => property_id,
          "dimension_headers" => dimension_headers,
          "metric_headers" => metric_headers,
          "rows" => rows,
          "row_count" => row_count,
          "quota" => quota
        }
      end

      private

      def validate_property_id!(value)
        return if value.is_a?(String) && value.match?(/\A\d{1,50}\z/)

        raise RemoteError, "Access report is invalid"
      end

      def validate_headers!(dimensions, metrics)
        headers = Array(dimensions) + Array(metrics)
        valid = dimensions.is_a?(Array) &&
                metrics.is_a?(Array) &&
                headers.length.between?(1, 64) &&
                headers.all? { |header| valid_header?(header) } &&
                headers.uniq.length == headers.length
        raise RemoteError, "Access report is invalid" unless valid

        headers
      end

      def validate_rows!(rows, headers)
        valid = rows.is_a?(Array) &&
                rows.length <= 100_000 &&
                rows.all? { |row| valid_row?(row, headers) }
        raise RemoteError, "Access report is invalid" unless valid
      end

      def validate_summary!(rows, row_count, quota)
        return if row_count.is_a?(Integer) && row_count >= rows.length && quota.is_a?(Hash)

        raise RemoteError, "Access report is invalid"
      end

      def valid_header?(value)
        value.is_a?(String) && value.match?(/\A[A-Za-z][A-Za-z0-9_]{0,127}\z/)
      end

      def valid_row?(row, headers)
        row.is_a?(Hash) &&
          row.keys.all?(String) &&
          row.keys.sort == headers.sort &&
          row.values.all? do |value|
            value.is_a?(String) && value.valid_encoding? && value.bytesize <= 1_048_576
          end
      end
    end

    # Compares a governance snapshot with strict local expectations.
    class Auditor
      EXPECTED_COLLECTIONS = {
        "expected_channel_groups" => %w[channel_groups display_name],
        "expected_calculated_metrics" => %w[calculated_metrics display_name],
        "expected_event_create_rules" => %w[event_create_rules destination_event],
        "expected_event_edit_rules" => %w[event_edit_rules display_name]
      }.freeze

      def initialize(snapshot:, settings:)
        @snapshot = snapshot
        @settings = settings || {}
      end

      def call
        findings = []
        findings.concat(stream_findings)
        findings.concat(identity_findings)
        findings.concat(collection_findings)
        Result.new(snapshot: @snapshot, findings:)
      end

      private

      def stream_findings
        if @snapshot.stream_settings.empty? && stream_requirements?
          return [
            finding(
              "missing_web_stream",
              "stream_settings",
              "A web stream is required before stream-level governance settings can be checked"
            )
          ]
        end

        @snapshot.stream_settings.flat_map do |stream|
          findings = []
          if @settings["enhanced_measurement_required"] &&
             !stream.enhanced_measurement.fetch("stream_enabled", false)
            findings << finding("enhanced_measurement_disabled", stream.stream_name,
                                "Enhanced measurement is required but disabled")
          end
          if @settings["email_redaction_required"] &&
             !stream.data_redaction.fetch("email_redaction_enabled", false)
            findings << finding("email_redaction_disabled", stream.stream_name,
                                "Email redaction is required but disabled")
          end
          if @settings["query_parameter_redaction_required"] &&
             !stream.data_redaction.fetch("query_parameter_redaction_enabled", false)
            findings << finding("query_redaction_disabled", stream.stream_name,
                                "Query-parameter redaction is required but disabled")
          end
          findings
        end
      end

      def stream_requirements?
        %w[
          enhanced_measurement_required email_redaction_required
          query_parameter_redaction_required
        ].any? { |name| @settings[name] }
      end

      def identity_findings
        findings = []
        expected = @settings["reporting_identity"]
        actual = @snapshot.reporting_identity["reporting_identity"]
        if expected && expected != actual
          findings << finding(
            "reporting_identity_mismatch",
            "reporting_identity",
            "Reporting identity is #{actual.inspect}; expected #{expected.inspect}"
          )
        end
        if @settings["bigquery_link_required"] && @snapshot.bigquery_links.empty?
          findings << finding("missing_bigquery_link", "bigquery_links", "At least one BigQuery link is required")
        end
        findings
      end

      def collection_findings
        EXPECTED_COLLECTIONS.flat_map do |setting, (collection, identity)|
          actual = @snapshot.public_send(collection).filter_map { |item| item[identity] }
          Array(@settings[setting]).filter_map do |expected|
            next if actual.include?(expected)

            finding("missing_#{collection.delete_suffix("s")}", collection,
                    "Expected #{collection.tr("_", " ")} entry #{expected.inspect} was not found")
          end
        end
      end

      def finding(code, resource, message)
        Finding.new(severity: "warning", code:, resource:, message:)
      end
    end
  end
end
