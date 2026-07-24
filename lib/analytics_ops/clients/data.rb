# frozen_string_literal: true

require_relative "data_result_normalization"

module AnalyticsOps
  module Clients
    # Narrow adapter around Google's generated Data API client.
    class Data
      include DataResultNormalization

      PACKAGE_REQUIREMENT = Gem::Requirement.new("~> 0.9.0")
      MATCH_TYPES = {
        "exact" => :EXACT,
        "begins_with" => :BEGINS_WITH,
        "ends_with" => :ENDS_WITH,
        "contains" => :CONTAINS,
        "full_regexp" => :FULL_REGEXP,
        "partial_regexp" => :PARTIAL_REGEXP
      }.freeze
      NUMERIC_OPERATIONS = {
        "equal" => :EQUAL,
        "less_than" => :LESS_THAN,
        "less_than_or_equal" => :LESS_THAN_OR_EQUAL,
        "greater_than" => :GREATER_THAN,
        "greater_than_or_equal" => :GREATER_THAN_OR_EQUAL
      }.freeze

      QUOTA_FIELDS = %i[
        tokens_per_day
        tokens_per_hour
        tokens_per_project_per_hour
        concurrent_requests
        server_errors_per_project_per_hour
        potentially_thresholded_requests_per_hour
      ].freeze

      def initialize(client: nil, service_account: nil, transport: :grpc, timeout: nil, logger: nil)
        unless service_account.nil? || service_account.is_a?(ServiceAccount)
          raise ConfigurationError, "service_account must be an AnalyticsOps::ServiceAccount"
        end

        @client = client
        @service_account = service_account
        @transport = validate_transport(transport)
        @timeout = validate_timeout(timeout)
        @logger = logger
      end

      def run(property_id, definition)
        unless definition.is_a?(Reports::Definition)
          raise InvalidRequestError, "report must be an AnalyticsOps::Reports::Definition"
        end

        response = if definition.realtime?
                     invoke(:run_realtime_report, realtime_request(property_id, definition))
                   else
                     invoke(:run_report, standard_request(property_id, definition))
                   end

        normalize_result(definition, response)
      end

      def batch(property_id, definitions)
        validate_batch_definitions!(definitions)

        property = property_name(property_id)
        requests = definitions.map do |definition|
          standard_request(property_id, definition).reject { |key| key == :property }
        end
        response = invoke(:batch_run_reports, property:, requests:)
        reports = array_field(response, :reports)
        unless reports.length == definitions.length
          raise RemoteError, "Google Data API returned a batch size that does not match the request"
        end

        definitions.zip(reports).map { |definition, report| normalize_result(definition, report) }.freeze
      end

      def metadata(property_id)
        property = property_name(property_id)
        @metadata_cache ||= {}
        @metadata_cache[property] ||= begin
          response = invoke(:get_metadata, name: "#{property}/metadata")
          Reports::Metadata.new(
            property_id:,
            dimensions: array_field(response, :dimensions).map { |value| normalize_field(value, "dimension") },
            metrics: array_field(response, :metrics).map { |value| normalize_field(value, "metric") }
          )
        end
      end

      def check_compatibility(property_id, definition)
        unless definition.is_a?(Reports::Definition) && !definition.realtime?
          raise InvalidRequestError, "compatibility requires a standard report definition"
        end

        response = invoke(
          :check_compatibility,
          property: property_name(property_id),
          dimensions: definition.dimensions.map { |name| { name: } },
          metrics: definition.metrics.map { |name| { name: } },
          dimension_filter: filter_request(definition.dimension_filter),
          metric_filter: filter_request(definition.metric_filter)
        )
        dimensions = compatibility_entries(response, :dimension_compatibilities)
        metrics = compatibility_entries(response, :metric_compatibilities)
        unless compatibility_names(dimensions) == definition.dimensions.sort &&
               compatibility_names(metrics) == definition.metrics.sort
          raise RemoteError, "Google Data API returned compatibility fields that do not match the request"
        end

        Reports::Compatibility.new(
          report_name: definition.name,
          dimensions:,
          metrics:
        )
      end

      def available?
        generated_client = translate_errors { client }
        generated_client.respond_to?(:run_report) && generated_client.respond_to?(:run_realtime_report) &&
          generated_client.respond_to?(:batch_run_reports) && generated_client.respond_to?(:get_metadata) &&
          generated_client.respond_to?(:check_compatibility)
      end

      def compatibility
        specification = Gem::Specification.find_by_name("google-analytics-data")
        Canonical.immutable(
          "package" => specification.name,
          "version" => specification.version.to_s,
          "requirement" => PACKAGE_REQUIREMENT.to_s,
          "supported" => PACKAGE_REQUIREMENT.satisfied_by?(specification.version),
          "transport" => @transport.to_s
        )
      rescue Gem::LoadError => error
        raise UnsupportedCapabilityError, Redaction.message(error.message)
      end

      private

      def client
        @client ||= begin
          unless @service_account
            raise AuthenticationError, "Analytics Ops requires configured service-account credentials"
          end

          require "google/analytics/data"
          Google::Analytics::Data.analytics_data(transport: @transport) do |config|
            config.credentials = @service_account.__send__(:credentials, access: :read)
            config.timeout = @timeout if @timeout
          end
        end
      end

      def standard_request(property_id, definition)
        request = common_request(property_id, definition).merge(
          offset: definition.offset,
          date_ranges: definition.date_ranges.map do |range|
            {
              start_date: range.fetch("start_date"),
              end_date: range.fetch("end_date"),
              name: range["name"]
            }.compact
          end
        )
        request[:keep_empty_rows] = true if definition.dimensions.empty?
        request
      end

      def realtime_request(property_id, definition)
        common_request(property_id, definition)
      end

      def common_request(property_id, definition)
        {
          property: property_name(property_id),
          dimensions: definition.dimensions.map { |name| { name: } },
          metrics: definition.metrics.map { |name| { name: } },
          dimension_filter: filter_request(definition.dimension_filter),
          metric_filter: filter_request(definition.metric_filter),
          order_bys: definition.order_bys.map { |order| order_request(order) },
          limit: definition.limit,
          return_property_quota: true
        }.compact
      end

      def filter_request(filter)
        return nil unless filter

        if filter.key?("and")
          return { and_group: { expressions: filter.fetch("and").map do |child|
            filter_request(child)
          end } }
        end
        if filter.key?("or")
          return { or_group: { expressions: filter.fetch("or").map do |child|
            filter_request(child)
          end } }
        end
        return { not_expression: filter_request(filter.fetch("not")) } if filter.key?("not")

        leaf_filter_request(filter)
      end

      def leaf_filter_request(filter)
        request = { field_name: filter.fetch("field") }
        if filter.key?("match_type")
          request[:string_filter] = {
            match_type: MATCH_TYPES.fetch(filter.fetch("match_type")),
            value: filter.fetch("value"),
            case_sensitive: filter.fetch("case_sensitive")
          }
        end
        if filter.key?("in_list")
          request[:in_list_filter] = {
            values: filter.fetch("in_list"),
            case_sensitive: filter.fetch("case_sensitive")
          }
        end
        request[:numeric_filter] = numeric_filter_request(filter) if filter.key?("operation")
        request[:between_filter] = between_filter_request(filter) if filter.key?("between")
        request[:empty_filter] = {} if filter.key?("null")
        { filter: request }
      end

      def numeric_filter_request(filter)
        number = filter.fetch("value")
        {
          operation: NUMERIC_OPERATIONS.fetch(filter.fetch("operation")),
          value: numeric_value(number)
        }
      end

      def between_filter_request(filter)
        lower, upper = filter.fetch("between")
        {
          from_value: numeric_value(lower),
          to_value: numeric_value(upper)
        }
      end

      def numeric_value(number)
        number.is_a?(Integer) ? { int64_value: number } : { double_value: number }
      end

      def order_request(order)
        selector = order.key?("metric") ? :metric : :dimension
        name_key = selector == :metric ? :metric_name : :dimension_name
        {
          selector => { name_key => order.fetch(selector.to_s) },
          desc: order.fetch("desc")
        }
      end

      def invoke(method_name, request)
        target = request[:property] || request[:name]
        SafeLogging.write(
          @logger,
          :info,
          "google_data_request",
          "method" => method_name.to_s,
          "property" => target
        )
        generated_client = translate_errors { client }
        unless generated_client.respond_to?(method_name)
          raise UnsupportedCapabilityError, "Installed Google Data client does not support #{method_name}"
        end

        translate_errors { generated_client.public_send(method_name, request) }
      end

      def translate_errors(&)
        ErrorTranslation.call(&)
      end

      def validate_batch_definitions!(definitions)
        valid = definitions.is_a?(Array) &&
                definitions.length.between?(1, Reports::OverviewResult::MAX_REPORTS) &&
                definitions.all? { |definition| definition.is_a?(Reports::Definition) && !definition.realtime? }
        raise InvalidRequestError, "batch must contain 1 to 5 standard report definitions" unless valid

        return if definitions.map(&:name).uniq.length == definitions.length

        raise InvalidRequestError, "batch report definitions must have unique names"
      end

      def normalize_field(value, kind)
        api_name = remote_string(field(value, :api_name), "#{kind} API name")
        ui_name = optional_string(field(value, :ui_name), "#{kind} UI name")
        description = optional_string(field(value, :description), "#{kind} description")
        category = optional_string(field(value, :category), "#{kind} category")
        deprecated = array_field(value, :deprecated_api_names).map do |name|
          remote_string(name, "deprecated #{kind} API name")
        end
        blocked = array_field(value, :blocked_reasons).map { |reason| enum_name(reason) }
        Reports::Field.new(
          api_name:,
          ui_name:,
          description:,
          category:,
          kind:,
          custom_definition: metadata_boolean(field(value, :custom_definition)),
          deprecated_api_names: deprecated,
          data_type: optional_enum_name(field(value, :type)),
          expression: optional_string(field(value, :expression), "#{kind} expression"),
          blocked_reasons: blocked
        )
      end

      def compatibility_entries(response, field_name)
        array_field(response, field_name).map do |entry|
          metadata = field(entry, field_name == :dimension_compatibilities ? :dimension_metadata : :metric_metadata)
          {
            "api_name" => remote_string(field(metadata, :api_name), "compatibility API name"),
            "compatibility" => enum_name(field(entry, :compatibility))
          }
        end
      end

      def compatibility_names(entries)
        names = entries.map { |entry| entry.fetch("api_name") }
        unless names.uniq.length == names.length
          raise RemoteError,
                "Google Data API returned duplicate compatibility fields"
        end

        names.sort
      end

      def optional_enum_name(value)
        return nil if value.nil?

        enum_name(value)
      end

      def enum_name(value)
        name = value.respond_to?(:name) ? value.name : value
        string = name.to_s
        raise RemoteError, "Google Data API returned an invalid enum" unless string.match?(/\A[A-Z][A-Z0-9_]*\z/)

        string.downcase
      end

      def values(row, name)
        array_field(row, name).map { |value| remote_string(field(value, :value), "row value") }
      end

      def normalize_metadata(response)
        response_metadata = field(response, :metadata)
        result = {}
        if response_metadata
          result = {
            "data_loss_from_other_row" => metadata_boolean(field(response_metadata, :data_loss_from_other_row)),
            "subject_to_thresholding" => metadata_boolean(field(response_metadata, :subject_to_thresholding)),
            "currency_code" => optional_string(field(response_metadata, :currency_code), "currency code"),
            "time_zone" => optional_string(field(response_metadata, :time_zone), "time zone"),
            "empty_reason" => optional_string(field(response_metadata, :empty_reason), "empty reason"),
            "sampling" => sampling(response_metadata)
          }
        end
        result["property_quota"] = quota(field(response, :property_quota))
        result.reject { |_key, value| value.nil? || value == [] }
      end

      def sampling(response_metadata)
        array_field(response_metadata, :sampling_metadatas).map do |sample|
          {
            "samples_read_count" => nonnegative_integer(field(sample, :samples_read_count), "sampling counter"),
            "sampling_space_size" => nonnegative_integer(field(sample, :sampling_space_size), "sampling counter")
          }
        end
      end

      def quota(value)
        return nil unless value

        QUOTA_FIELDS.each_with_object({}) do |name, result|
          status = field(value, name)
          next unless status

          result[name.to_s] = {
            "consumed" => nonnegative_integer(field(status, :consumed), "quota counter"),
            "remaining" => nonnegative_integer(field(status, :remaining), "quota counter")
          }
        end
      end

      def property_name(property_id)
        unless property_id.is_a?(String) && property_id.match?(/\A\d{1,50}\z/)
          raise ConfigurationError, "Invalid property ID; expected a numeric string"
        end

        "properties/#{property_id}"
      end

      def field(value, name)
        return nil if value.nil?
        return value.public_send(name) if value.respond_to?(name)
        return value[name] if value.respond_to?(:key?) && value.key?(name)
        return value[name.to_s] if value.respond_to?(:key?) && value.key?(name.to_s)

        nil
      end

      def array_field(value, name)
        Array(field(value, name))
      end

      def optional_string(value, label)
        return nil if value.nil?

        string = remote_string(value, label)
        string.empty? ? nil : string
      end

      def remote_string(value, label)
        raise RemoteError, "Google Data API returned an invalid #{label}" unless value.is_a?(String)

        string = value.encode(Encoding::UTF_8)
        raise EncodingError unless string.valid_encoding?

        string
      rescue EncodingError
        raise RemoteError, "Google Data API returned an invalid #{label}"
      end

      def nonnegative_integer(value, label)
        return 0 if value.nil?
        return value if value.is_a?(Integer) && !value.negative?

        raise RemoteError, "Google Data API returned an invalid #{label}"
      end

      def response_row_count(response, default)
        value = field(response, :row_count)
        return default if value.nil?
        return value if value.is_a?(Integer) && !value.negative?

        raise RemoteError, "Google Data API returned an invalid row count"
      end

      def metadata_boolean(value)
        return false if value.nil?
        return value if [true, false].include?(value)

        raise RemoteError, "Google Data API returned an invalid metadata boolean"
      end

      def validate_transport(value)
        transport = value.to_sym if value.respond_to?(:to_sym)
        return transport if %i[grpc rest].include?(transport)

        raise ConfigurationError, "transport must be grpc or rest"
      end

      def validate_timeout(value)
        return nil if value.nil?
        return value if [Integer, Float].any? { |type| value.is_a?(type) } && value.finite? && value.positive?

        raise ConfigurationError, "timeout must be a finite positive number"
      end
    end
  end
end
