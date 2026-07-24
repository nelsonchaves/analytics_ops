# frozen_string_literal: true

require "csv"
require "securerandom"

module AnalyticsOps
  module Reports
    # Immutable receipt for one bounded CSV export.
    class ExportResult < Resources::Value
      fields :path, :rows, :headers
    end

    # Atomic, spreadsheet-safe streaming export for report pages.
    module CSVExport
      module_function

      def write(path, pages)
        destination = validated_path(path)
        temporary = File.join(
          File.dirname(destination),
          ".#{File.basename(destination)}.#{Process.pid}.#{SecureRandom.hex(6)}.tmp"
        )
        headers = nil
        row_count = nil
        File.open(temporary, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
          headers, row_count = write_pages(file, pages)
          file.flush
          file.fsync
        end
        File.rename(temporary, destination)
        File.chmod(0o600, destination)
        ExportResult.new(path: destination, rows: row_count, headers:)
      rescue AnalyticsOps::Error
        raise
      rescue SystemCallError => error
        raise ConfigurationError, "Cannot write CSV export: #{Redaction.message(error.message)}"
      ensure
        File.unlink(temporary) if temporary && File.exist?(temporary)
      end

      def write_pages(file, pages)
        headers = nil
        row_count = 0
        pages.each do |page|
          headers, written = write_page(file, page, headers)
          row_count += written
        end
        raise RemoteError, "CSV export did not receive a report page" unless headers

        [headers, row_count]
      end
      private_class_method :write_pages

      def write_page(file, page, headers)
        raise InvalidRequestError, "CSV export pages must be report results" unless page.is_a?(Result)

        if headers
          raise RemoteError, "Paginated report headers changed during export" unless page.headers == headers
        else
          headers = page.headers
          file.write(CSV.generate_line(headers))
        end
        page.rows.each do |row|
          file.write(CSV.generate_line(headers.map { |header| safe_cell(row.fetch(header)) }))
        end
        [headers, page.rows.length]
      end
      private_class_method :write_page

      def safe_cell(value)
        string = value.to_s.gsub(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/, "?")
        string.match?(/\A(?:[\p{Space}\uFEFF]*[=+\-@]|[\t\r\n])/) ? "'#{string}" : string
      end
      private_class_method :safe_cell

      def validated_path(value)
        unless value.is_a?(String) && !value.empty? && value.length <= 4_096 &&
               !value.match?(/[\u0000-\u001f\u007f]/)
          raise ConfigurationError, "CSV output path is invalid"
        end

        expanded = File.expand_path(value)
        directory = File.dirname(expanded)
        raise ConfigurationError, "CSV output directory does not exist" unless File.directory?(directory)

        expanded
      end
      private_class_method :validated_path
    end
  end
end
