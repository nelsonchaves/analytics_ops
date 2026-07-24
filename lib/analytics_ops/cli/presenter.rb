# frozen_string_literal: true

require_relative "presenter_csv"

module AnalyticsOps
  class CLI
    # Formats gem-owned values for terminal and automation consumers.
    class Presenter
      include PresenterCSV

      OVERVIEW_LABELS = {
        "overview_totals" => "Totals",
        "overview_trend" => "Daily trend",
        "overview_acquisition" => "Traffic acquisition",
        "overview_landing_pages" => "Landing pages",
        "overview_devices" => "Devices"
      }.freeze

      def initialize(out:, format:)
        @out = out
        @format = format
      end

      def render(value, status: CLI::SUCCESS)
        if value.is_a?(Reports::ExportResult)
          @format == "json" ? @out.write(json(value)) : @out.puts(human(value))
          return status
        end

        case @format
        when "json"
          @out.write(json(value))
        when "csv"
          @out.write(csv(value))
        else
          @out.puts(human(value))
        end
        status
      end

      def render_properties(accounts)
        return render(accounts) unless @format == "human"
        return write("No accessible Google Analytics properties found") if accounts.empty?

        lines = accounts.flat_map do |account|
          ["Account #{display(account.id)}: #{display(account.display_name)}"] + account.properties.map do |property|
            "  Property #{display(property.fetch("id"))}: #{display(property.fetch("display_name"))}"
          end
        end
        write(lines.join("\n"))
      end

      def render_connections(connections)
        return render(connections) unless @format == "human"
        if connections.empty?
          return write("No Google connections saved. Run `analytics-ops setup --service-account PATH`.")
        end

        lines = connections.map do |connection|
          status = connection.fetch("available") ? "ready" : "key unavailable"
          in_use = connection.fetch("in_use") ? " · in use" : ""
          "#{display(connection.fetch("name"))}: #{status}#{in_use}"
        end
        write(lines.join("\n"))
      end

      def render_profiles(profiles)
        return render(profiles) unless @format == "human"

        lines = profiles.map do |profile|
          marker = profile.fetch("selected") ? "*" : " "
          connection = profile["connection"] || "not connected"
          "#{marker} #{display(profile.fetch("name"))}: property #{display(profile.fetch("property_id"))} " \
            "· connection #{display(connection)}"
        end
        write(lines.join("\n"))
      end

      def render_selection(selection)
        return render(selection) unless @format == "human"

        write(
          "Using profile #{display(selection.fetch("profile"))} with connection " \
          "#{display(selection.fetch("connection"))}."
        )
      end

      def json(value)
        payload = serializable(value)
        "#{JSON.pretty_generate(Canonical.normalize(payload))}\n"
      end

      def human_plan(plan, detailed: false)
        lines = [
          "Plan for profile #{display(plan.profile)} / property #{display(plan.property_id)}",
          "Snapshot: #{display(plan.snapshot_fingerprint)}",
          "Changes: #{plan.changes.length}; findings: #{plan.findings.length}"
        ]
        plan.changes.each do |change|
          lines.concat(human_plan_change(change, detailed:))
        end
        plan.findings.each do |finding|
          lines << "  #{display(finding.severity).upcase.ljust(12)} #{display(finding.resource_identity)}: " \
                   "#{display(finding.message)}"
        end
        lines.join("\n")
      end

      private

      def human_plan_change(change, detailed:)
        lines = [
          "  #{display(change.operation).upcase.ljust(6)} #{display(change.resource_type)} " \
          "#{display(change.resource_identity)}"
        ]
        return lines unless detailed

        lines << "    before: #{complete_display(JSON.generate(Canonical.normalize(change.before)))}"
        lines << "    after:  #{complete_display(JSON.generate(Canonical.normalize(change.after)))}"
        lines << "    rollback: #{complete_display(change.rollback)}"
      end

      def serializable(value)
        case value
        when Array
          value.map { |item| serializable(item) }
        when Hash
          value.to_h { |key, item| [key.to_s, serializable(item)] }
        else
          value.respond_to?(:to_h) ? serializable(value.to_h) : value
        end
      end

      def human(value)
        case value
        when Plan
          human_plan(value)
        when Snapshot
          "Snapshot #{display(value.fingerprint)}\n" \
          "#{JSON.pretty_generate(Canonical.normalize(safe_human_value(value.to_h)))}"
        when Workspace::DoctorResult
          human_doctor(value)
        when Workspace::Verification
          "#{value.converged ? "Converged" : "Drift found"}: #{value.plan.changes.length} planned changes"
        when Applier::Result
          "Apply #{value.status}: #{value.applied.length} changes completed"
        else
          human_analytics_value(value)
        end
      end

      def human_analytics_value(value)
        case value
        when Reports::Result
          human_report(value)
        when Reports::OverviewResult
          human_overview(value)
        when Reports::FieldList
          human_fields(value)
        when Reports::RecipeList
          human_recipes(value)
        when Reports::Compatibility
          human_compatibility(value)
        when Reports::ExportResult
          "Exported #{value.rows} rows to #{complete_display(value.path)}"
        else
          human_operations_value(value)
        end
      end

      def human_operations_value(value)
        case value
        when Health::Result
          human_health(value)
        when Governance::Result
          human_governance(value)
        when Governance::ChangeHistory
          human_change_history(value)
        when Governance::AccessReport
          human_access_report(value)
        when BigQuery::Result
          human_bigquery(value)
        when Portfolio::Result
          human_portfolio(value)
        when Portfolio::Collection
          human_portfolio_collection(value)
        when Array
          human_discovery(value)
        else
          JSON.pretty_generate(Canonical.normalize(serializable(value)))
        end
      end

      def human_bigquery(value)
        lines = [
          "Experimental BigQuery report #{display(value.name)} — #{value.rows.length} rows · " \
          "#{value.bytes_processed} bytes processed"
        ]
        return (lines << "No rows returned").join("\n") if value.rows.empty?

        widths = value.headers.to_h do |header|
          values = value.rows.map { |row| display(row.fetch(header)) }
          [header, ([header.length] + values.map(&:length)).max.clamp(1, 60)]
        end
        lines << table_row(value.headers, widths)
        lines << value.headers.map { |header| "-" * widths.fetch(header) }.join("-+-")
        value.rows.each do |row|
          lines << table_row(value.headers.map { |header| row.fetch(header) }, widths, headers: value.headers)
        end
        lines.join("\n")
      end

      def human_governance(result)
        snapshot = result.snapshot
        lines = [
          "Experimental governance audit for property #{display(snapshot.property_id)}",
          "#{snapshot.stream_settings.length} web streams · #{snapshot.channel_groups.length} channel groups · " \
          "#{snapshot.calculated_metrics.length} calculated metrics · #{snapshot.bigquery_links.length} BigQuery links"
        ]
        if result.findings.empty?
          lines << "OK       No configured governance mismatch found"
        else
          result.findings.each do |finding|
            status = display(finding.severity).upcase.ljust(8)
            lines << "#{status} #{display(finding.code)}: #{display(finding.message)}"
          end
        end
        lines.join("\n")
      end

      def human_change_history(value)
        heading = "Experimental change history for property #{display(value.property_id)}"
        lines = ["#{heading} — #{value.events.length} events"]
        value.events.each do |event|
          lines << "#{display(event["change_time"] || "unknown time")} · " \
                   "#{display(event["actor_type"] || "unknown actor")} · #{Array(event["changes"]).length} changes"
          Array(event["changes"]).each do |change|
            lines << "  #{display(change.fetch("action")).upcase.ljust(10)} #{display(change.fetch("resource"))}"
          end
        end
        lines.join("\n")
      end

      def human_access_report(value)
        value.dimension_headers
        value.metric_headers
        report = Reports::Result.new(
          name: "access_report",
          kind: "standard",
          dimension_headers: value.dimension_headers,
          metric_headers: value.metric_headers,
          rows: value.rows,
          row_count: value.row_count,
          metadata: { "quota" => value.quota }
        )
        [
          "Experimental aggregate Data API quota access for property #{display(value.property_id)}",
          *human_report_table(report)
        ]
          .join("\n")
      end

      def human_portfolio_collection(collection)
        lines = ["Portfolio #{display(collection.name)} — #{collection.entries.length} properties"]
        collection.entries.each do |entry|
          lines.concat(human_portfolio_entry(collection.kind, entry))
        end
        lines.join("\n")
      end

      def human_portfolio_entry(kind, entry)
        identity = portfolio_identity(entry)
        return ["ERROR    #{identity}: #{display(entry.error.fetch("message"))}"] if entry.status == "error"
        return [human_portfolio_health_entry(identity, entry)] if kind == "health"

        rows = entry.result.fetch("rows").length
        ["OK       #{identity}: #{rows} returned rows"] +
          portfolio_report_table(entry.result).map { |line| "  #{line}" }
      end

      def portfolio_identity(entry)
        identity = "#{display(entry.profile)} (property #{display(entry.property_id)})"
        labels = entry.labels.map { |name, value| "#{display(name)}=#{display(value)}" }.join(", ")
        labels.empty? ? identity : "#{identity} · #{labels}"
      end

      def human_portfolio_health_entry(identity, entry)
        status = entry.result.fetch("healthy") ? "OK" : "ISSUES"
        findings = entry.result.fetch("findings").count { |finding| finding.fetch("severity") != "ok" }
        "#{status.ljust(8)} #{identity}: #{findings} findings"
      end

      def portfolio_report_table(payload)
        result = Reports::Result.new(
          name: payload.fetch("name"),
          kind: payload.fetch("kind"),
          dimension_headers: payload.fetch("dimension_headers"),
          metric_headers: payload.fetch("metric_headers"),
          rows: payload.fetch("rows"),
          row_count: payload.fetch("row_count"),
          metadata: payload.fetch("metadata")
        )
        human_report_table(result)
      end

      def human_health(result)
        current = result.summary.fetch("current")
        lines = [
          "Analytics health for #{display(result.profile)} / property #{display(result.property_id)}",
          "Current: #{display(current.fetch("sessions"))} sessions · " \
          "#{display(current.fetch("activeUsers"))} users · #{display(current.fetch("keyEvents"))} key events"
        ]
        result.findings.each do |finding|
          lines << "#{display(finding.severity).upcase.ljust(8)} #{display(finding.code)}: #{display(finding.message)}"
        end
        lines.join("\n")
      end

      def human_fields(list)
        return "No matching report fields found" if list.fields.empty?

        list.fields.map do |field|
          custom = field.custom_definition ? " · custom" : ""
          name = display(field.ui_name || field.api_name)
          "#{display(field.kind).ljust(9)} #{display(field.api_name)} — #{name}#{custom}"
        end.join("\n")
      end

      def human_recipes(list)
        list.recipes.map do |recipe|
          "#{display(recipe.name).ljust(32)} #{display(recipe.kind).ljust(8)} #{display(recipe.source)}"
        end.join("\n")
      end

      def human_compatibility(value)
        lines = ["Report #{display(value.report_name)} is #{value.compatible ? "compatible" : "not compatible"}"]
        (value.dimensions + value.metrics).each do |entry|
          lines << "  #{display(entry.fetch("compatibility")).upcase.ljust(14)} #{display(entry.fetch("api_name"))}"
        end
        lines.join("\n")
      end

      def human_doctor(value)
        value.checks.map do |check|
          status = display(check.fetch("status")).upcase.ljust(11)
          "#{status} #{display(check.fetch("name"))}: #{display(check.fetch("detail"))}"
        end.join("\n")
      end

      def human_report(result)
        [
          "Report #{display(result.name)} (#{display(result.kind)}) — #{result.row_count} rows",
          *human_report_table(result)
        ].join("\n")
      end

      def human_overview(overview)
        lines = ["Overview for property #{display(overview.property_id)}"]
        overview.reports.each do |report|
          lines << ""
          lines << OVERVIEW_LABELS.fetch(report.name, report.name)
          lines.concat(human_report_table(report))
        end
        lines.join("\n")
      end

      def human_portfolio(portfolio)
        headers = %w[profile property_id period active_users sessions key_events]
        rows = portfolio.entries.map(&:to_h)
        widths = headers.to_h do |header|
          values = rows.map { |row| display(row.fetch(header)) }
          [header, ([header.length] + values.map(&:length)).max.clamp(1, 60)]
        end
        lines = ["Portfolio overview — #{portfolio.entries.length} property/period rows"]
        lines << table_row(headers, widths)
        lines << headers.map { |header| "-" * widths.fetch(header) }.join("-+-")
        rows.each do |row|
          lines << table_row(headers.map { |header| row.fetch(header) }, widths, headers:)
        end
        lines.join("\n")
      end

      def human_report_table(result)
        return ["No rows returned"] if result.rows.empty?

        widths = result.headers.to_h do |header|
          values = result.rows.map { |row| display(row.fetch(header)) }
          [header, ([display(header).length] + values.map(&:length)).max.clamp(1, 60)]
        end
        lines = [table_row(result.headers, widths)]
        lines << result.headers.map { |header| "-" * widths.fetch(header) }.join("-+-")
        result.rows.each do |row|
          lines << table_row(result.headers.map { |header| row.fetch(header) }, widths, headers: result.headers)
        end
        lines
      end

      def table_row(values, widths, headers: values)
        values.zip(headers).map do |value, header|
          truncate_cell(complete_display(value), widths.fetch(header)).ljust(widths.fetch(header))
        end.join(" | ")
      end

      def truncate_cell(value, width)
        return value if value.length <= width
        return "…" if width == 1

        left = (width - 1) / 2
        right = width - left - 1
        "#{value.slice(0, left)}…#{value.slice(-right, right)}"
      end

      def human_discovery(accounts)
        return "No accessible Google Analytics accounts found" if accounts.empty?

        accounts.flat_map do |account|
          lines = ["Account #{display(account.id)}: #{display(account.display_name)}"]
          account.properties.each do |property|
            lines << "  Property #{display(property.fetch("id"))}: #{display(property.fetch("display_name"))}"
            property.fetch("streams").each do |stream|
              lines << "    Stream #{display(stream.fetch("id"))}: #{display(stream.fetch("display_name"))} " \
                       "(#{display(stream.fetch("type"))})"
            end
          end
          lines
        end.join("\n")
      end

      def display(value)
        Redaction.message(value)
      end

      def complete_display(value)
        Redaction.text(value)
      end

      def safe_human_value(value)
        case value
        when Hash
          value.to_h { |key, child| [key, safe_human_value(child)] }
        when Array
          value.map { |child| safe_human_value(child) }
        when String
          display(value)
        else
          value
        end
      end

      def write(message)
        @out.puts message
        CLI::SUCCESS
      end
    end
  end
end
