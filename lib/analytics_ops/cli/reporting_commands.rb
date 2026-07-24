# frozen_string_literal: true

module AnalyticsOps
  # Command-line consumer of the public Analytics Ops API.
  class CLI
    # Implements date-aware reporting and multi-property portfolio commands.
    module ReportingCommands
      private

      def run_portfolio
        portfolio = @portfolio_loader.call(
          config: @options.fetch(:config),
          store: service_account_store,
          workspace_loader: @workspace_loader,
          service_account_loader: @service_account_loader,
          transport: @options.fetch(:transport),
          timeout: @options[:timeout],
          logger: operation_logger
        )
        ranges = report_date_ranges
        concurrency = @options.fetch(:concurrency, 4)
        case @arguments
        when []
          result = ranges ? portfolio.overview(date_ranges: ranges) : portfolio.overview
          render(result)
        when ["health"]
          health_ranges = ranges && ensure_comparison(ranges)
          result = if health_ranges
                     portfolio.health(date_ranges: health_ranges, concurrency:)
                   else
                     portfolio.health(concurrency:)
                   end
          render(result, status: result.success? ? SUCCESS : DRIFT)
        else
          unless @arguments.length == 2 && @arguments.first == "report"
            raise OptionParser::InvalidArgument, "portfolio accepts no arguments, `health`, or `report NAME`"
          end

          result = portfolio.report(@arguments.last, date_ranges: ranges, concurrency:)
          render(result, status: result.success? ? SUCCESS : REMOTE_ERROR)
        end
      end

      def render_workspace_overview(workspace)
        ranges = report_date_ranges
        render(ranges ? workspace.overview(date_ranges: ranges) : workspace.overview)
      end

      def render_workspace_report(workspace)
        name = required_report_name!("report")
        ranges = report_date_ranges
        definition = name == "custom" ? @options.fetch(:custom_definition) : name
        if @options.fetch(:all_rows)
          return render(
            workspace.export_report(
              definition,
              path: @options.fetch(:output),
              date_ranges: ranges,
              page_size: @options.fetch(:page_size, Workspace::DEFAULT_PAGE_SIZE),
              max_rows: @options.fetch(:max_rows, Workspace::MAX_EXPORT_ROWS)
            )
          )
        end

        render(ranges ? workspace.report(definition, date_ranges: ranges) : workspace.report(definition))
      end

      def render_workspace_fields(workspace)
        raise OptionParser::InvalidArgument, "fields accepts at most one SEARCH term" if @arguments.length > 1

        render(workspace.report_metadata(query: @arguments.first, kind: @options[:field_kind]))
      end

      def render_workspace_compatibility(workspace)
        name = required_report_name!("compatibility")
        render(workspace.report_compatibility(name))
      end

      def render_workspace_health(workspace)
        ranges = report_date_ranges
        result = ranges ? workspace.health(date_ranges: ensure_comparison(ranges)) : workspace.health
        render(result, status: result.healthy? ? SUCCESS : DRIFT)
      end

      def render_workspace_raw_report(workspace)
        name = required_report_name!("raw")
        ranges = report_date_ranges
        render(
          workspace.raw_report(
            name,
            date_ranges: ranges,
            limit: @options.fetch(:limit, 1_000)
          )
        )
      end

      def render_workspace_funnel(workspace)
        name = required_report_name!("funnel")
        ranges = report_date_ranges
        render(workspace.funnel(name, date_ranges: ranges))
      end

      def ensure_comparison(ranges)
        return ranges if ranges.length == 2

        selected = ranges.fetch(0)
        Reports::Period.resolve(
          start_date: selected.fetch("start_date"),
          end_date: selected.fetch("end_date"),
          compare: true
        )
      rescue InvalidRequestError
        days = @options[:last_days] || Reports::Period::DEFAULT_DAYS
        Reports::Period.resolve(last_days: days, compare: true)
      end

      def report_date_ranges
        Reports::Period.resolve(
          last_days: @options[:last_days],
          start_date: @options[:start_date],
          end_date: @options[:end_date],
          compare: @options.fetch(:compare)
        )
      end
    end

    include ReportingCommands
  end
end
