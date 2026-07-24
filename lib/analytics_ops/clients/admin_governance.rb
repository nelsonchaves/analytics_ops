# frozen_string_literal: true

module AnalyticsOps
  module Clients
    # Experimental read-only Admin API governance operations.
    module AdminGovernance
      def governance_snapshot(property_id)
        property = property_name(property_id)
        streams = list_streams(property_id).select { |stream| stream.type == "web" }.sort_by(&:id)
        Governance::Snapshot.new(
          property_id:,
          stream_settings: governance_stream_settings(streams),
          reporting_identity: resource_hash(
            get(:get_reporting_identity_settings, name: "#{property}/reportingIdentitySettings")
          ),
          attribution: resource_hash(get(:get_attribution_settings, name: "#{property}/attributionSettings")),
          channel_groups: normalized_resource_list(:list_channel_groups, parent: property),
          calculated_metrics: normalized_resource_list(:list_calculated_metrics, parent: property),
          event_create_rules: streams.flat_map do |stream|
            normalized_resource_list(:list_event_create_rules, parent: stream.name)
          end,
          event_edit_rules: streams.flat_map do |stream|
            normalized_resource_list(:list_event_edit_rules, parent: stream.name)
          end,
          bigquery_links: normalized_resource_list(:list_big_query_links, parent: property)
        )
      end

      def change_history(property_id, limit: 100, days: 30)
        validate_bounded_integer!(limit, "history limit", 1, 200)
        validate_bounded_integer!(days, "history days", 1, 365)
        property = property_name(property_id)
        account = property_access(property_id).parent
        unless account.is_a?(String) && account.match?(%r{\Aaccounts/\d{1,50}\z})
          raise RemoteError, "Google Admin API returned an invalid parent account"
        end

        now = Time.now.utc
        events = list_first(
          :search_change_history_events,
          {
            account:,
            property:,
            earliest_change_time: now - (days * 86_400),
            latest_change_time: now,
            page_size: limit
          },
          limit
        ).map { |event| normalize_change_history_event(event) }
        Governance::ChangeHistory.new(property_id:, events:)
      end

      def access_report(property_id, date_ranges:, limit: 1_000)
        validate_bounded_integer!(limit, "access report limit", 1, 100_000)
        unless date_ranges.is_a?(Array) && date_ranges.length.between?(1, 2)
          raise InvalidRequestError, "Access report requires one or two date ranges"
        end

        response = get(
          :run_access_report,
          entity: property_name(property_id),
          dimensions: [{ dimension_name: "accessDateHour" }],
          metrics: [{ metric_name: "dataApiQuotaPropertyTokensConsumed" }],
          date_ranges: date_ranges.map do |range|
            { start_date: range.fetch("start_date"), end_date: range.fetch("end_date") }
          end,
          limit:,
          return_entity_quota: true,
          include_all_users: false,
          expand_groups: false
        )
        normalize_access_report(property_id, response)
      rescue KeyError
        raise InvalidRequestError, "Access report date range is invalid"
      end

      private

      def governance_stream_settings(streams)
        streams.map do |stream|
          Governance::StreamSettings.new(
            stream_id: stream.id,
            stream_name: stream.name,
            enhanced_measurement: resource_hash(
              get(:get_enhanced_measurement_settings, name: "#{stream.name}/enhancedMeasurementSettings")
            ),
            data_redaction: resource_hash(
              get(:get_data_redaction_settings, name: "#{stream.name}/dataRedactionSettings")
            )
          )
        end
      end
    end
  end
end
