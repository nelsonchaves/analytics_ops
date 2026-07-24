# frozen_string_literal: true

module AnalyticsOps
  # Reopens the read-only MCP server to add report discovery tools.
  class MCPServer
    # Report catalog, field metadata, and compatibility MCP tools.
    module DiscoveryTools
      private

      def define_report_discovery_tools
        define_report_list_tool
        define_field_list_tool
        define_compatibility_tool
      end

      def define_report_list_tool
        owner = self
        server.define_tool(
          name: "analytics_list_reports",
          title: "List Analytics Reports",
          description: "List safe built-in and locally configured report recipes.",
          input_schema: PROFILE_INPUT,
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |profile: nil, server_context: nil|
          owner.__send__(:respond, server_context) { owner.__send__(:workspace, profile).report_recipes }
        end
      end

      def define_field_list_tool
        owner = self
        server.define_tool(
          name: "analytics_list_report_fields",
          title: "Find Analytics Report Fields",
          description: "Search property-aware GA4 dimensions and metrics before constructing a report.",
          input_schema: {
            type: "object",
            additionalProperties: false,
            properties: PROFILE_INPUT.fetch(:properties).merge(
              query: { type: "string", minLength: 1, maxLength: 128 },
              kind: { type: "string", enum: %w[dimension metric] }
            )
          },
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |profile: nil, query: nil, kind: nil, server_context: nil|
          owner.__send__(:respond, server_context) do
            owner.__send__(:workspace, profile).report_metadata(query:, kind:)
          end
        end
      end

      def define_compatibility_tool
        owner = self
        server.define_tool(
          name: "analytics_check_report",
          title: "Check Analytics Report Compatibility",
          description: "Check whether a built-in or configured report's fields work together for this property.",
          input_schema: {
            type: "object",
            additionalProperties: false,
            required: ["report"],
            properties: PROFILE_INPUT.fetch(:properties).merge(
              report: { type: "string", pattern: "^[a-z][a-z0-9_-]{0,63}$" }
            )
          },
          output_schema: OBJECT_OUTPUT,
          annotations: READ_ONLY_ANNOTATIONS
        ) do |report:, profile: nil, server_context: nil|
          owner.__send__(:respond, server_context) do
            owner.__send__(:workspace, profile).report_compatibility(report)
          end
        end
      end
    end

    include DiscoveryTools
  end
end
