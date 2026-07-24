# frozen_string_literal: true

module AnalyticsOps
  module Clients
    # Normalizes experimental governance, access, and history API responses.
    module AdminGovernanceNormalization
      private

      def normalized_resource_list(method_name, parent:)
        list(method_name, parent:, page_size: 200)
          .map { |item| resource_hash(item) }
          .sort_by { |item| item.fetch("name", "") }
      end

      def normalize_change_history_event(value)
        event = resource_hash(value)
        raw_changes = Array(event["changes"])
        if raw_changes.length > 1_000
          raise RemoteError, "Google Admin API returned too many changes in one history event"
        end

        filtered = event.fetch("changes_filtered", false)
        unless [true, false].include?(filtered)
          raise RemoteError, "Google Admin API returned an invalid change-history filter flag"
        end

        {
          "id" => remote_string(event["id"], "change-history ID"),
          "change_time" => remote_string(event["change_time"], "change-history time"),
          "actor_type" => remote_string(event["actor_type"], "change-history actor type"),
          "changes_filtered" => filtered,
          "changes" => raw_changes.map { |change| normalize_history_change(change) }
        }
      end

      def normalize_history_change(change)
        raise RemoteError, "Google Admin API returned an invalid change-history change" unless change.is_a?(Hash)

        {
          "resource" => remote_string(change["resource"], "changed resource"),
          "action" => remote_string(change["action"], "change action")
        }
      end

      def normalize_access_report(property_id, response)
        dimensions = access_headers(response, :dimension_headers, :dimension_name, "access dimension header")
        metrics = access_headers(response, :metric_headers, :metric_name, "access metric header")
        headers = dimensions + metrics
        rows = array_field(response, :rows).map { |row| normalize_access_row(row, headers) }
        row_count = field(response, :row_count)
        unless row_count.is_a?(Integer) && row_count >= rows.length
          raise RemoteError, "Google Admin API returned an invalid access row count"
        end

        Governance::AccessReport.new(
          property_id:,
          dimension_headers: dimensions,
          metric_headers: metrics,
          rows:,
          row_count:,
          quota: field(response, :quota) ? resource_hash(field(response, :quota)) : {}
        )
      end

      def access_headers(response, collection, field_name, label)
        array_field(response, collection).map do |header|
          remote_string(field(header, field_name), label)
        end
      end

      def normalize_access_row(row, headers)
        values = array_field(row, :dimension_values).map do |item|
          remote_string(field(item, :value), "access dimension value")
        end
        values += array_field(row, :metric_values).map do |item|
          remote_string(field(item, :value), "access metric value")
        end
        raise RemoteError, "Google Admin API returned an invalid access row" unless values.length == headers.length

        headers.zip(values).to_h
      end

      def validate_bounded_integer!(value, label, minimum, maximum)
        return if value.is_a?(Integer) && value.between?(minimum, maximum)

        raise InvalidRequestError, "#{label} must be between #{minimum} and #{maximum}"
      end
    end
  end
end
