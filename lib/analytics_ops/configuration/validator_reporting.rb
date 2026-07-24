# frozen_string_literal: true

module AnalyticsOps
  module Configuration
    # Reopens the strict validator to add reporting configuration validation.
    class Validator
      # Validation for health settings, labels, and user-defined reports.
      module ReportingValidation
        private

        def validate_health(raw, profile_path)
          return nil if raw.nil?

          path = "#{profile_path}.health"
          health = hash!(raw, path)
          exact_keys!(health, HEALTH_KEYS, path)
          defaults = Health::DEFAULTS
          {
            "expected_events" => validate_event_names(
              health.fetch("expected_events", defaults.fetch("expected_events")),
              "#{path}.expected_events"
            ),
            "minimum_sessions" => integer!(
              health.fetch("minimum_sessions", defaults.fetch("minimum_sessions")),
              "#{path}.minimum_sessions", minimum: 0, maximum: 1_000_000_000
            ),
            "traffic_drop_percent" => percentage_setting(health, defaults, "traffic_drop_percent", path),
            "key_event_drop_percent" => percentage_setting(health, defaults, "key_event_drop_percent", path),
            "unassigned_percent" => percentage_setting(health, defaults, "unassigned_percent", path),
            "not_set_percent" => percentage_setting(health, defaults, "not_set_percent", path)
          }
        end

        def percentage_setting(settings, defaults, name, path)
          percentage!(settings.fetch(name, defaults.fetch(name)), "#{path}.#{name}")
        end

        def validate_labels(raw, profile_path)
          path = "#{profile_path}.labels"
          labels = hash!(raw, path)
          raise ConfigurationError, "#{path} can contain at most 16 labels" if labels.length > 16

          labels.sort.to_h do |name, value|
            validate_name!(name, "#{path} key")
            label = string!(value, "#{path}.#{name}")
            unless !label.empty? && label.length <= 64 && !label.match?(/[\u0000-\u001f\u007f]/)
              raise ConfigurationError, "#{path}.#{name} must be a printable string of at most 64 characters"
            end

            [name, label]
          end
        end

        def validate_reports(raw, profile_path)
          path = "#{profile_path}.reports"
          reports = hash!(raw, path)
          raise ConfigurationError, "#{path} can contain at most 50 reports" if reports.length > 50

          reports.sort.to_h do |name, value|
            validate_name!(name, "#{path} key")
            item_path = "#{path}.#{name}"
            report = hash!(value, item_path)
            exact_keys!(report, REPORT_KEYS, item_path)
            [name, configured_report(name, report, item_path)]
          rescue InvalidRequestError => error
            raise ConfigurationError, "#{item_path}: #{error.message}"
          end
        end

        def configured_report(name, report, item_path)
          kind = enum!(report.fetch("kind", "standard"), Reports::Definition::KINDS, "#{item_path}.kind")
          date_ranges = report.fetch(
            "date_ranges",
            kind == "standard" ? Reports::Catalog::STANDARD_DATE_RANGE : []
          )
          Reports::Definition.new(
            name:,
            kind:,
            dimensions: report.fetch("dimensions", []),
            metrics: required(report, "metrics", item_path),
            date_ranges:,
            dimension_filter: report["dimension_filter"],
            metric_filter: report["metric_filter"],
            order_bys: report.fetch("order_bys", []),
            limit: report.fetch("limit", 100)
          )
        end
      end

      include ReportingValidation
    end
  end
end
