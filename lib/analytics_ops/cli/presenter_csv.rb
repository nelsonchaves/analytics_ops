# frozen_string_literal: true

module AnalyticsOps
  class CLI
    # CSV formatting isolated from the human and JSON presenter paths.
    module PresenterCSV
      private

      def csv(value)
        return portfolio_csv(value) if value.is_a?(Portfolio::Collection) && value.kind == "report"
        return tabular_csv(value.headers, value.rows) if value.is_a?(BigQuery::Result)
        unless value.is_a?(Reports::Result)
          raise OptionParser::InvalidArgument, "CSV output is only valid for report results"
        end

        tabular_csv(value.headers, value.rows)
      end

      def tabular_csv(headers, rows)
        lines = [headers.map { |header| csv_cell(header) }]
        rows.each { |row| lines << headers.map { |header| csv_cell(row.fetch(header)) } }
        encode_csv(lines)
      end

      def portfolio_csv(value)
        successful = successful_portfolio_entries(value)
        headers = shared_report_headers(successful)
        label_names = successful.flat_map { |entry| entry.labels.keys }.uniq.sort
        output_headers = portfolio_headers(headers, label_names)
        lines = [output_headers.map { |header| csv_cell(header) }]
        successful.each do |entry|
          lines.concat(portfolio_entry_rows(entry, headers, label_names))
        end
        encode_csv(lines)
      end

      def successful_portfolio_entries(value)
        unless value.success?
          raise RemoteError, "Portfolio CSV requires every property to succeed; use JSON to inspect isolated failures"
        end

        value.entries.select { |entry| entry.status == "ok" }
      end

      def shared_report_headers(entries)
        reports = entries.map(&:result)
        headers = Array(reports.first&.fetch("dimension_headers", []))
        headers += Array(reports.first&.fetch("metric_headers", []))
        same = reports.all? do |report|
          report.fetch("dimension_headers") + report.fetch("metric_headers") == headers
        end
        raise RemoteError, "Portfolio report headers differ across profiles" unless same

        headers
      end

      def portfolio_headers(report_headers, label_names)
        headers = %w[profile property_id] + label_names.map { |name| "label_#{name}" } + report_headers
        unless headers.uniq.length == headers.length
          raise RemoteError, "Portfolio CSV context columns conflict with report headers"
        end

        headers
      end

      def portfolio_entry_rows(entry, headers, label_names)
        labels = label_names.map { |name| entry.labels.fetch(name, "") }
        entry.result.fetch("rows").map do |row|
          values = [entry.profile, entry.property_id] + labels + headers.map { |header| row.fetch(header) }
          values.map { |value| csv_cell(value) }
        end
      end

      def encode_csv(lines)
        "#{lines.map { |line| line.map { |cell| csv_field(cell) }.join(",") }.join("\n")}\n"
      end

      def csv_cell(value)
        string = value.to_s.gsub(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/, "?")
        dangerous = string.match?(/\A(?:[\p{Space}\uFEFF]*[=+\-@]|[\t\r\n])/)
        dangerous ? "'#{string}" : string
      end

      def csv_field(value)
        string = value.to_s
        return string unless string.match?(/[",\r\n]/)

        "\"#{string.gsub("\"", "\"\"")}\""
      end
    end
  end
end
