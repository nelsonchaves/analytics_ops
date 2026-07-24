# frozen_string_literal: true

module AnalyticsOps
  # Reopens the read-only MCP server to add experimental inspection tools.
  class MCPServer
    # Experimental read-only BigQuery and governance MCP tools.
    module ExperimentalTools
      private

      def define_experimental_read_tools
        define_profile_tool(
          "analytics_governance",
          "Audit Analytics Governance",
          "Read broader GA4 governance settings. This is experimental and cannot change them.",
          OBJECT_OUTPUT
        ) { |profile| workspace(profile).governance }
        define_profile_tool(
          "analytics_access_report",
          "Read Aggregate Analytics API Usage",
          "Read aggregate Data API quota usage by hour without user-email or IP fields. This is experimental.",
          OBJECT_OUTPUT
        ) { |profile| workspace(profile).access_report }
        define_bigquery_report_tool
        define_funnel_tool
      end

      def define_bigquery_report_tool
        owner = self
        server.define_tool(
          name: "analytics_run_bigquery_report",
          title: "Run Cost-Capped BigQuery Report",
          description: "Run one fixed, read-only BigQuery recipe. No arbitrary SQL is accepted.",
          input_schema: experimental_report_schema(
            "report",
            { type: "string", enum: BigQuery::RECIPE_NAMES },
            limit: { type: "integer", minimum: 1, maximum: 1_000 }
          ),
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |report:, profile: nil, limit: 100, last_days: nil, start_date: nil, end_date: nil,
                compare: false, server_context: nil|
          owner.__send__(:respond, server_context) do
            raise InvalidRequestError, "BigQuery reports do not support comparison ranges" if compare

            ranges = owner.__send__(:date_ranges, last_days:, start_date:, end_date:, compare:)
            owner.__send__(:workspace, profile).raw_report(report, date_ranges: ranges, limit:)
          end
        end
      end

      def define_funnel_tool
        owner = self
        server.define_tool(
          name: "analytics_run_funnel",
          title: "Run Aggregate Analytics Funnel",
          description: "Run one configured aggregate funnel through the cost-capped BigQuery connection.",
          input_schema: experimental_report_schema(
            "funnel",
            { type: "string", pattern: "^[A-Za-z][A-Za-z0-9_]{0,63}$" }
          ),
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |funnel:, profile: nil, last_days: nil, start_date: nil, end_date: nil,
                compare: false, server_context: nil|
          owner.__send__(:respond, server_context) do
            raise InvalidRequestError, "Funnel reports do not support comparison ranges" if compare

            ranges = owner.__send__(:date_ranges, last_days:, start_date:, end_date:, compare:)
            owner.__send__(:workspace, profile).funnel(funnel, date_ranges: ranges)
          end
        end
      end

      def experimental_report_schema(name, definition, extra = {})
        {
          type: "object",
          additionalProperties: false,
          required: [name],
          properties: PROFILE_INPUT.fetch(:properties)
                                   .merge(PERIOD_PROPERTIES)
                                   .merge(name.to_sym => definition)
                                   .merge(extra)
        }
      end
    end

    include ExperimentalTools
  end
end
