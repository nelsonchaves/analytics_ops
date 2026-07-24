# frozen_string_literal: true

require "date"
require "bigdecimal"
require "time"

module AnalyticsOps
  module Clients
    # Optional official BigQuery client boundary. It exposes no arbitrary SQL API.
    class BigQuery
      PROJECT_ID = /\A[a-z][a-z0-9-]{4,28}[a-z0-9]\z/
      DATASET = /\A[A-Za-z_][A-Za-z0-9_]{0,1023}\z/
      RECIPES = {
        "event_counts" => lambda do |table|
          <<~SQL
            SELECT event_name, COUNT(*) AS event_count
            FROM `#{table}`
            WHERE _TABLE_SUFFIX BETWEEN @start_suffix AND @end_suffix
            GROUP BY event_name
            ORDER BY event_count DESC
            LIMIT @row_limit
          SQL
        end,
        "daily_events" => lambda do |table|
          <<~SQL
            SELECT event_date, COUNT(*) AS event_count
            FROM `#{table}`
            WHERE _TABLE_SUFFIX BETWEEN @start_suffix AND @end_suffix
            GROUP BY event_date
            ORDER BY event_date
            LIMIT @row_limit
          SQL
        end,
        "page_views" => lambda do |table|
          <<~SQL
            SELECT
              REGEXP_REPLACE(
                (SELECT value.string_value FROM UNNEST(event_params) WHERE key = 'page_location'),
                r'\\?.*$',
                ''
              ) AS page_location,
              COUNT(*) AS page_views
            FROM `#{table}`
            WHERE _TABLE_SUFFIX BETWEEN @start_suffix AND @end_suffix
              AND event_name = 'page_view'
            GROUP BY page_location
            ORDER BY page_views DESC
            LIMIT @row_limit
          SQL
        end,
        "event_sample" => lambda do |table|
          <<~SQL
            SELECT
              event_date,
              TIMESTAMP_MICROS(event_timestamp) AS event_time,
              event_name,
              platform,
              device.category AS device_category
            FROM `#{table}`
            WHERE _TABLE_SUFFIX BETWEEN @start_suffix AND @end_suffix
            ORDER BY event_timestamp DESC
            LIMIT @row_limit
          SQL
        end
      }.freeze

      def initialize(settings:, service_account: nil, client: nil, timeout: nil, logger: nil)
        @settings = validate_settings(settings)
        @service_account = service_account
        @client = client
        @timeout = timeout
        @logger = logger
      end

      def run(definition)
        unless definition.is_a?(AnalyticsOps::BigQuery::Definition)
          raise InvalidRequestError, "BigQuery report must be a BigQuery::Definition"
        end

        sql = RECIPES.fetch(definition.name).call(table_pattern)
        params = {
          start_suffix: definition.start_suffix,
          end_suffix: definition.end_suffix,
          row_limit: definition.limit
        }
        execute_query(definition.name, sql, params, definition.limit)
      end

      def run_funnel(definition, start_suffix:, end_suffix:)
        unless definition.is_a?(Funnels::Definition)
          raise InvalidRequestError, "funnel must be an AnalyticsOps::Funnels::Definition"
        end
        unless [start_suffix, end_suffix].all? { |value| value.is_a?(String) && value.match?(/\A\d{8}\z/) } &&
               start_suffix <= end_suffix
          raise InvalidRequestError, "Funnel date range is invalid"
        end

        sql, params = funnel_query(definition, start_suffix:, end_suffix:)
        execute_query("funnel_#{definition.name}", sql, params, definition.steps.length)
      end

      private

      def execute_query(name, sql, params, limit)
        dry_job = query_job(sql, params:, dryrun: true)
        bytes = job_bytes(dry_job)
        maximum = @settings.fetch("maximum_bytes_billed")
        if bytes > maximum
          raise QuotaError, "BigQuery report would process #{bytes} bytes, above the configured #{maximum}-byte limit"
        end

        job = query_job(sql, params:, dryrun: false)
        translate_errors { job.wait_until_done! }
        raise RemoteError, "BigQuery report failed" if job.respond_to?(:failed?) && job.failed?

        data = translate_errors { job.data }
        rows = normalize_rows(data, limit)
        headers = rows.first&.keys || schema_headers(data)
        AnalyticsOps::BigQuery::Result.new(
          name:,
          headers:,
          rows:,
          bytes_processed: job_bytes(job, fallback: bytes),
          maximum_bytes_billed: maximum
        )
      end

      def funnel_query(definition, start_suffix:, end_suffix:)
        params = {
          start_suffix:,
          end_suffix:,
          event_names: definition.steps.map(&:event_name)
        }
        ctes = [funnel_base_cte]
        ctes.concat(funnel_step_ctes(definition, params))
        [funnel_sql(ctes, funnel_count_queries(definition)), params]
      end

      def funnel_base_cte
        <<~SQL.chomp
          base_events AS (
            SELECT user_pseudo_id, event_name, event_timestamp
            FROM `#{table_pattern}`
            WHERE _TABLE_SUFFIX BETWEEN @start_suffix AND @end_suffix
              AND user_pseudo_id IS NOT NULL
              AND event_name IN UNNEST(@event_names)
          )
        SQL
      end

      def funnel_step_ctes(definition, params)
        definition.steps.each_with_index do |step, index|
          number = index + 1
          params[:"step_#{number}_event"] = step.event_name
          params[:"step_#{number}_name"] = step.name
        end
        definition.steps.each_index.map do |index|
          number = index + 1
          previous = number - 1
          join = number == 1 ? "" : "JOIN step_#{previous} previous USING (user_pseudo_id)"
          time_condition = number == 1 ? "" : "AND event_timestamp > previous.step_#{previous}_at"
          <<~SQL.chomp
            step_#{number} AS (
              SELECT user_pseudo_id, MIN(event_timestamp) AS step_#{number}_at
              FROM base_events
              #{join}
              WHERE event_name = @step_#{number}_event
                #{time_condition}
              GROUP BY user_pseudo_id
            )
          SQL
        end
      end

      def funnel_count_queries(definition)
        definition.steps.each_index.map do |index|
          number = index + 1
          "SELECT #{number} AS step, @step_#{number}_name AS step_name, COUNT(*) AS users FROM step_#{number}"
        end
      end

      def funnel_sql(ctes, count_queries)
        <<~SQL
          WITH
          #{ctes.join(",\n")}
          , counts AS (
            #{count_queries.join("\nUNION ALL\n")}
          )
          SELECT
            step,
            step_name,
            users,
            SAFE_DIVIDE(users, FIRST_VALUE(users) OVER (ORDER BY step)) AS completion_rate
          FROM counts
          ORDER BY step
        SQL
      end

      def client
        @client ||= begin
          unless @service_account
            raise AuthenticationError,
                  "Analytics Ops requires configured service-account credentials"
          end

          require "google/cloud/bigquery"
          Google::Cloud::Bigquery.new(
            project_id: @settings.fetch("project_id"),
            credentials: @service_account.__send__(:credentials, access: :bigquery),
            timeout: @timeout
          )
        rescue LoadError
          raise UnsupportedCapabilityError,
                "BigQuery support is optional; add `gem \"google-cloud-bigquery\", \"~> 1.64\"` and run bundle install"
        end
      end

      def query_job(sql, params:, dryrun:)
        SafeLogging.write(
          @logger,
          :info,
          "google_bigquery_request",
          "dry_run" => dryrun,
          "project" => @settings.fetch("project_id")
        )
        options = {
          params:,
          dryrun:,
          standard_sql: true,
          maximum_bytes_billed: @settings.fetch("maximum_bytes_billed")
        }
        translate_errors do
          client.query_job(sql, **options) do |job|
            job.location = @settings.fetch("location") if job.respond_to?(:location=)
          end
        end
      end

      def table_pattern
        "#{@settings.fetch("project_id")}.#{@settings.fetch("dataset")}.events_*"
      end

      def validate_settings(value)
        unless value.is_a?(Hash) && value["experimental"] == true &&
               PROJECT_ID.match?(value["project_id"].to_s) &&
               DATASET.match?(value["dataset"].to_s) &&
               value["maximum_bytes_billed"].is_a?(Integer) &&
               value["maximum_bytes_billed"].positive?
          raise ConfigurationError, "BigQuery configuration is invalid"
        end

        Canonical.immutable(value)
      end

      def job_bytes(job, fallback: 0)
        value = job.respond_to?(:bytes_processed) ? job.bytes_processed : nil
        value ||= fallback
        return value if value.is_a?(Integer) && !value.negative?

        raise RemoteError, "BigQuery returned an invalid processed-byte count"
      end

      def normalize_rows(data, limit)
        rows = []
        data.each do |row|
          raise RemoteError, "BigQuery returned too many rows" if rows.length >= limit
          raise RemoteError, "BigQuery returned an invalid row" unless row.respond_to?(:to_h)

          rows << row.to_h.to_h { |key, value| [safe_header(key), safe_value(value)] }
        end
        rows
      end

      def schema_headers(data)
        return [] unless data.respond_to?(:schema) && data.schema.respond_to?(:fields)

        data.schema.fields.map { |field| safe_header(field.name) }
      end

      def safe_header(value)
        string = value.to_s
        return string if string.match?(/\A[A-Za-z_][A-Za-z0-9_]{0,127}\z/)

        raise RemoteError, "BigQuery returned an invalid field name"
      end

      def safe_value(value)
        case value
        when String
          raise RemoteError, "BigQuery returned invalid UTF-8" unless value.valid_encoding?

          value
        when Integer, TrueClass, FalseClass, NilClass
          value
        when Float
          raise RemoteError, "BigQuery returned a non-finite value" unless value.finite?

          value
        when Date, DateTime, Time
          value.iso8601
        else
          return value.to_s("F") if defined?(BigDecimal) && value.is_a?(BigDecimal)

          raise RemoteError, "BigQuery returned an unsupported value"
        end
      end

      def translate_errors(&)
        ErrorTranslation.call(&)
      end
    end
  end
end
