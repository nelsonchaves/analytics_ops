# frozen_string_literal: true

module AnalyticsOps
  module Clients
    # Strict normalization of generated Data API report responses.
    module DataResultNormalization
      private

      def normalize_result(definition, response)
        dimension_headers = response_headers(response, :dimension_headers, "dimension header")
        metric_headers = response_headers(response, :metric_headers, "metric header")
        validate_result_headers!(definition, dimension_headers, metric_headers)
        response_rows = array_field(response, :rows)
        if response_rows.length > definition.limit
          raise RemoteError, "Google Data API returned more rows than the requested limit"
        end

        rows = response_rows.map { |row| normalize_result_row(row, dimension_headers, metric_headers) }
        Reports::Result.new(
          name: definition.name,
          kind: definition.kind,
          dimension_headers:,
          metric_headers:,
          rows:,
          row_count: response_row_count(response, rows.length),
          metadata: normalize_metadata(response)
        )
      end

      def response_headers(response, collection, label)
        array_field(response, collection).map do |header|
          remote_string(field(header, :name), label)
        end
      end

      def validate_result_headers!(definition, dimensions, metrics)
        expected_dimensions = definition.dimensions.dup
        expected_dimensions << "dateRange" if definition.date_ranges.length > 1
        return if dimensions == expected_dimensions && metrics == definition.metrics

        raise RemoteError, "Google Data API returned headers that do not match the requested report"
      end

      def normalize_result_row(row, dimension_headers, metric_headers)
        dimensions = values(row, :dimension_values)
        metrics = values(row, :metric_values)
        unless dimensions.length == dimension_headers.length && metrics.length == metric_headers.length
          raise RemoteError, "Google Data API returned a row that does not match its headers"
        end

        dimension_headers.zip(dimensions).to_h.merge(metric_headers.zip(metrics).to_h)
      end
    end
  end
end
