# frozen_string_literal: true

module AnalyticsOps
  # Reopens the read-only MCP server to add custom reporting tools.
  class MCPServer
    # Bounded custom-report MCP tool with property-aware validation.
    module CustomReportTool
      FIELD_PATTERN = "^[a-z][a-zA-Z0-9_]*(?::[a-zA-Z][a-zA-Z0-9_]*)?$"

      private

      def define_custom_report_tool
        owner = self
        server.define_tool(
          name: "analytics_run_custom_report",
          title: "Run Custom Analytics Report",
          description: "Run a bounded, property-validated custom GA4 report. This tool is read-only.",
          input_schema: custom_report_schema,
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |metrics:, profile: nil, dimensions: [], filters: [], limit: 100,
                last_days: nil, start_date: nil, end_date: nil, compare: false, server_context: nil|
          owner.__send__(:respond, server_context) do
            ranges = owner.__send__(:date_ranges, last_days:, start_date:, end_date:, compare:) ||
                     Reports::Catalog::STANDARD_DATE_RANGE
            definition = owner.__send__(
              :mcp_custom_definition,
              dimensions:,
              metrics:,
              filters:,
              date_ranges: ranges,
              limit:
            )
            owner.__send__(:workspace, profile).report(definition)
          end
        end
      end

      def custom_report_schema
        {
          type: "object",
          additionalProperties: false,
          required: ["metrics"],
          properties: PROFILE_INPUT.fetch(:properties).merge(PERIOD_PROPERTIES).merge(
            dimensions: custom_field_array(9, minimum: 0),
            metrics: custom_field_array(10, minimum: 1),
            filters: custom_filter_schema,
            limit: { type: "integer", minimum: 1, maximum: 1_000 }
          )
        }
      end

      def custom_field_array(maximum, minimum:)
        {
          type: "array",
          minItems: minimum,
          maxItems: maximum,
          uniqueItems: true,
          items: { type: "string", pattern: FIELD_PATTERN }
        }
      end

      def custom_filter_schema
        {
          type: "array",
          maxItems: 20,
          items: {
            type: "object",
            additionalProperties: false,
            required: %w[field value],
            properties: {
              field: { type: "string", pattern: FIELD_PATTERN },
              value: { type: "string", minLength: 1, maxLength: 1_024 }
            }
          }
        }
      end

      def mcp_custom_definition(dimensions:, metrics:, filters:, date_ranges:, limit:)
        expressions = filters.map do |filter|
          {
            "field" => filter.fetch(:field, filter["field"]),
            "match_type" => "exact",
            "value" => filter.fetch(:value, filter["value"])
          }
        end
        Reports::Definition.new(
          name: "ai_custom_report",
          kind: "standard",
          dimensions:,
          metrics:,
          date_ranges:,
          dimension_filter: expressions.length > 1 ? { "and" => expressions } : expressions.first,
          limit:
        )
      end
    end

    include CustomReportTool
  end
end
