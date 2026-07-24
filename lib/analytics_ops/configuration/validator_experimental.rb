# frozen_string_literal: true

module AnalyticsOps
  module Configuration
    # Reopens the strict validator to add opt-in feature validation.
    class Validator
      # Validation for opt-in BigQuery, funnel, and governance features.
      module ExperimentalValidation
        private

        def validate_funnels(raw, profile_path)
          path = "#{profile_path}.funnels"
          funnels = hash!(raw, path)
          raise ConfigurationError, "#{path} can contain at most 20 funnels" if funnels.length > 20

          funnels.sort.to_h do |name, value|
            validate_name!(name, "#{path} key")
            item_path = "#{path}.#{name}"
            funnel = hash!(value, item_path)
            exact_keys!(funnel, FUNNEL_KEYS, item_path)
            unless boolean!(required(funnel, "experimental", item_path), "#{item_path}.experimental")
              raise ConfigurationError, "#{item_path}.experimental must be true"
            end

            [name, validated_funnel(name, funnel, item_path)]
          rescue InvalidRequestError => error
            raise ConfigurationError, "#{item_path}: #{error.message}"
          end
        end

        def validated_funnel(name, funnel, item_path)
          raw_steps = array!(required(funnel, "steps", item_path), "#{item_path}.steps")
          steps = raw_steps.map.with_index do |step, index|
            step_path = "#{item_path}.steps[#{index}]"
            value = hash!(step, step_path)
            exact_keys!(value, FUNNEL_STEP_KEYS, step_path)
            {
              "name" => string!(required(value, "name", step_path), "#{step_path}.name"),
              "event_name" => string!(required(value, "event_name", step_path), "#{step_path}.event_name")
            }
          end
          Funnels::Definition.new(name:, steps:)
        end

        def validate_bigquery(raw, profile_path)
          return nil if raw.nil?

          path = "#{profile_path}.bigquery"
          settings = hash!(raw, path)
          exact_keys!(settings, BIGQUERY_KEYS, path)
          unless boolean!(required(settings, "experimental", path), "#{path}.experimental")
            raise ConfigurationError, "#{path}.experimental must be true"
          end

          project_id = string!(required(settings, "project_id", path), "#{path}.project_id")
          dataset = string!(required(settings, "dataset", path), "#{path}.dataset")
          location = string!(settings.fetch("location", "US"), "#{path}.location")
          validate_bigquery_names!(project_id, dataset, location, path)
          {
            "project_id" => project_id,
            "dataset" => dataset,
            "location" => location,
            "maximum_bytes_billed" => integer!(
              required(settings, "maximum_bytes_billed", path),
              "#{path}.maximum_bytes_billed",
              minimum: 1,
              maximum: 10_000_000_000_000_000
            ),
            "experimental" => true
          }
        end

        def validate_bigquery_names!(project_id, dataset, location, path)
          unless project_id.match?(/\A[a-z][a-z0-9-]{4,28}[a-z0-9]\z/)
            raise ConfigurationError, "#{path}.project_id is invalid"
          end
          unless dataset.match?(/\A[A-Za-z_][A-Za-z0-9_]{0,1023}\z/)
            raise ConfigurationError, "#{path}.dataset is invalid"
          end
          return if location.match?(/\A[A-Za-z][A-Za-z0-9-]{0,31}\z/)

          raise ConfigurationError, "#{path}.location is invalid"
        end

        def validate_governance(raw, profile_path)
          return nil if raw.nil?

          path = "#{profile_path}.governance"
          settings = hash!(raw, path)
          exact_keys!(settings, GOVERNANCE_KEYS, path)
          unless boolean!(required(settings, "experimental", path), "#{path}.experimental")
            raise ConfigurationError, "#{path}.experimental must be true"
          end

          governance_settings(settings, path)
        end

        def governance_settings(settings, path)
          result = { "experimental" => true }
          %w[
            enhanced_measurement_required email_redaction_required
            query_parameter_redaction_required bigquery_link_required
          ].each { |name| result[name] = boolean!(settings.fetch(name, false), "#{path}.#{name}") }
          if settings.key?("reporting_identity")
            result["reporting_identity"] = enum!(
              settings.fetch("reporting_identity"),
              %w[blended observed device_based],
              "#{path}.reporting_identity"
            )
          end
          %w[
            expected_channel_groups expected_calculated_metrics
            expected_event_create_rules expected_event_edit_rules
          ].each do |name|
            result[name] = printable_string_array(settings.fetch(name, []), "#{path}.#{name}")
          end
          result
        end

        def printable_string_array(raw, path)
          values = array!(raw, path).map.with_index do |value, index|
            string = string!(value, "#{path}[#{index}]")
            unless !string.empty? && string.length <= 128 && !string.match?(/[\u0000-\u001f\u007f]/)
              raise ConfigurationError, "#{path}[#{index}] must be a printable string of at most 128 characters"
            end

            string
          end
          ensure_unique_strings!(values, path)
        end
      end

      include ExperimentalValidation
    end
  end
end
