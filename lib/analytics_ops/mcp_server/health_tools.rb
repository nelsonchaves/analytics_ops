# frozen_string_literal: true

module AnalyticsOps
  # Reopens the read-only MCP server to add health tools.
  class MCPServer
    # Single-profile and portfolio health/report MCP tools.
    module HealthTools
      private

      def define_health_tools
        define_profile_health_tool
        define_portfolio_report_tool
        define_portfolio_health_tool
      end

      def define_profile_health_tool
        owner = self
        server.define_tool(
          name: "analytics_health",
          title: "Check Analytics Health",
          description: "Check traffic, expected events, acquisition quality, quota, and configuration drift.",
          input_schema: health_period_schema(profile: true),
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |profile: nil, last_days: nil, start_date: nil, end_date: nil, server_context: nil|
          owner.__send__(:respond, server_context) do
            ranges = owner.__send__(:date_ranges, last_days:, start_date:, end_date:, compare: true)
            target = owner.__send__(:workspace, profile)
            ranges ? target.health(date_ranges: ranges) : target.health
          end
        end
      end

      def define_portfolio_report_tool
        owner = self
        server.define_tool(
          name: "analytics_portfolio_report",
          title: "Run Report Across Analytics Properties",
          description: "Run one safe report across every configured profile with isolated per-property failures.",
          input_schema: {
            type: "object",
            additionalProperties: false,
            required: ["report"],
            properties: PERIOD_PROPERTIES.merge(
              report: { type: "string", pattern: "^[a-z][a-z0-9_-]{0,63}$" }
            )
          },
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |report:, last_days: nil, start_date: nil, end_date: nil, compare: false, server_context: nil|
          owner.__send__(:respond, server_context) do
            ranges = owner.__send__(:date_ranges, last_days:, start_date:, end_date:, compare:)
            target = owner.__send__(:portfolio)
            ranges ? target.report(report, date_ranges: ranges) : target.report(report)
          end
        end
      end

      def define_portfolio_health_tool
        owner = self
        server.define_tool(
          name: "analytics_portfolio_health",
          title: "Check Every Analytics Property",
          description: "Run deterministic health checks across every configured profile.",
          input_schema: health_period_schema(profile: false),
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |last_days: nil, start_date: nil, end_date: nil, server_context: nil|
          owner.__send__(:respond, server_context) do
            ranges = owner.__send__(:date_ranges, last_days:, start_date:, end_date:, compare: true)
            target = owner.__send__(:portfolio)
            ranges ? target.health(date_ranges: ranges) : target.health
          end
        end
      end
    end

    include HealthTools
  end
end
