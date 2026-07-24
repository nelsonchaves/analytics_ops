# frozen_string_literal: true

module AnalyticsOps
  # Reopens the read-only MCP server to add overview tools.
  class MCPServer
    # Overview MCP tools for one profile or a configured portfolio.
    module OverviewTools
      private

      def define_overview_tool
        owner = self
        server.define_tool(
          name: "analytics_overview",
          title: "Show Analytics Overview",
          description: "Use this for users, sessions, trends, acquisition, landing pages, and devices.",
          input_schema: period_schema(profile: true),
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |profile: nil, last_days: nil, start_date: nil, end_date: nil, compare: false, server_context: nil|
          owner.__send__(:respond, server_context) do
            ranges = owner.__send__(:date_ranges, last_days:, start_date:, end_date:, compare:)
            target = owner.__send__(:workspace, profile)
            ranges ? target.overview(date_ranges: ranges) : target.overview
          end
        end
      end

      def define_portfolio_tool
        owner = self
        server.define_tool(
          name: "analytics_portfolio",
          title: "Compare All Analytics Properties",
          description: "Use this for users, sessions, and key events across every configured property.",
          input_schema: period_schema(profile: false),
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |last_days: nil, start_date: nil, end_date: nil, compare: false, server_context: nil|
          owner.__send__(:respond, server_context) do
            ranges = owner.__send__(:date_ranges, last_days:, start_date:, end_date:, compare:)
            target = owner.__send__(:portfolio)
            ranges ? target.overview(date_ranges: ranges) : target.overview
          end
        end
      end
    end

    include OverviewTools
  end
end
