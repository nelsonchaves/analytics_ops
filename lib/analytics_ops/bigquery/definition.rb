# frozen_string_literal: true

require "date"

module AnalyticsOps
  # Optional, read-only GA4 BigQuery export support.
  module BigQuery
    RECIPE_NAMES = %w[event_counts daily_events page_views event_sample].freeze

    # Immutable, bounded request for one fixed BigQuery report recipe.
    class Definition
      attr_reader :name, :start_suffix, :end_suffix, :limit

      def initialize(name:, start_date:, end_date:, limit: 1_000)
        @name = validate_name(name)
        @start_suffix = suffix(start_date, "start_date")
        @end_suffix = suffix(end_date, "end_date")
        raise InvalidRequestError, "BigQuery start_date must not be after end_date" if @start_suffix > @end_suffix

        @limit = bounded_integer(limit, "limit", 1, 10_000)
        freeze
      end

      def self.from_date_ranges(name, date_ranges, limit: 1_000, today: Date.today)
        unless date_ranges.is_a?(Array) && date_ranges.length == 1
          raise InvalidRequestError, "BigQuery reports require exactly one date range"
        end

        range = date_ranges.first
        new(
          name:,
          start_date: resolve_date(range.fetch("start_date"), today:),
          end_date: resolve_date(range.fetch("end_date"), today:),
          limit:
        )
      rescue KeyError
        raise InvalidRequestError, "BigQuery report date range is invalid"
      end

      def to_h
        { "name" => name, "start_suffix" => start_suffix, "end_suffix" => end_suffix, "limit" => limit }
      end

      def self.resolve_date(value, today:)
        return today if value == "today"
        return today - 1 if value == "yesterday"

        relative = /\A(\d{1,4})daysAgo\z/.match(value.to_s)
        return today - relative[1].to_i if relative

        Date.iso8601(value)
      rescue Date::Error
        raise InvalidRequestError, "BigQuery report date is invalid"
      end
      private_class_method :resolve_date

      private

      def validate_name(value)
        name = value.to_s
        return name.freeze if RECIPE_NAMES.include?(name)

        raise InvalidRequestError, "Unknown BigQuery report #{value.inspect}; available: #{RECIPE_NAMES.join(", ")}"
      end

      def suffix(value, label)
        date = value.is_a?(Date) ? value : Date.iso8601(value.to_s)
        date.strftime("%Y%m%d").freeze
      rescue Date::Error
        raise InvalidRequestError, "BigQuery #{label} is invalid"
      end

      def bounded_integer(value, label, minimum, maximum)
        return value if value.is_a?(Integer) && value.between?(minimum, maximum)

        raise InvalidRequestError, "BigQuery #{label} must be between #{minimum} and #{maximum}"
      end
    end

    # Immutable, bounded result returned by the optional BigQuery adapter.
    class Result
      NAME = /\A[A-Za-z][A-Za-z0-9_]{0,71}\z/
      HEADER = /\A[A-Za-z_][A-Za-z0-9_]{0,127}\z/
      MAX_ROWS = 10_000
      MAX_CELL_BYTES = 1_048_576

      attr_reader :name, :headers, :rows, :bytes_processed, :maximum_bytes_billed

      def initialize(name:, headers:, rows:, bytes_processed:, maximum_bytes_billed:)
        validate_name!(name)
        validate_headers!(headers)
        normalized_rows = validate_rows(rows, headers)
        validate_byte_counts!(bytes_processed, maximum_bytes_billed)

        @name = name.dup.freeze
        @headers = Canonical.immutable(headers)
        @rows = Canonical.immutable(normalized_rows)
        @bytes_processed = bytes_processed
        @maximum_bytes_billed = maximum_bytes_billed
        freeze
      end

      def to_h
        {
          "experimental" => true,
          "name" => name,
          "headers" => headers,
          "rows" => rows,
          "row_count" => rows.length,
          "bytes_processed" => bytes_processed,
          "maximum_bytes_billed" => maximum_bytes_billed
        }
      end

      private

      def validate_name!(value)
        return if value.is_a?(String) && NAME.match?(value)

        raise RemoteError, "BigQuery result name is invalid"
      end

      def validate_headers!(values)
        valid = values.is_a?(Array) &&
                values.length <= 64 &&
                values.all? { |header| header.is_a?(String) && HEADER.match?(header) } &&
                values.uniq.length == values.length
        raise RemoteError, "BigQuery result headers are invalid" unless valid
      end

      def validate_rows(values, headers)
        raise RemoteError, "BigQuery result rows are invalid" unless values.is_a?(Array) && values.length <= MAX_ROWS

        values.map { |row| validate_row(row, headers) }
      end

      def validate_byte_counts!(processed, maximum)
        valid = processed.is_a?(Integer) &&
                !processed.negative? &&
                maximum.is_a?(Integer) &&
                maximum.positive? &&
                processed <= maximum
        raise RemoteError, "BigQuery result byte counts are invalid" unless valid
      end

      def validate_row(row, headers)
        unless row.is_a?(Hash) && row.keys.all?(String) && row.keys.sort == headers.sort
          raise RemoteError, "BigQuery result row does not match its headers"
        end

        row.to_h do |header, value|
          [header, validate_cell(value)]
        end
      end

      def validate_cell(value)
        case value
        when String
          unless value.valid_encoding? && value.bytesize <= MAX_CELL_BYTES
            raise RemoteError, "BigQuery result contains an invalid string"
          end
        when Float
          raise RemoteError, "BigQuery result contains a non-finite number" unless value.finite?
        when Integer, TrueClass, FalseClass, NilClass
          nil
        else
          raise RemoteError, "BigQuery result contains an unsupported value"
        end
        value
      end
    end
  end
end
