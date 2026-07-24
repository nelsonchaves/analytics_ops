# frozen_string_literal: true

module AnalyticsOps
  module Reports
    # One gem-owned field returned by the GA4 metadata endpoint.
    class Field < Resources::Value
      fields :api_name, :ui_name, :description, :category, :kind,
             :custom_definition, :deprecated_api_names, :data_type,
             :expression, :blocked_reasons
    end

    # Immutable property-aware catalog of report dimensions and metrics.
    class Metadata
      attr_reader :property_id, :dimensions, :metrics

      def initialize(property_id:, dimensions:, metrics:)
        unless property_id.is_a?(String) && property_id.match?(/\A\d{1,50}\z/)
          raise RemoteError, "Report metadata property ID is invalid"
        end
        unless dimensions.is_a?(Array) && dimensions.all?(Field) &&
               metrics.is_a?(Array) && metrics.all?(Field)
          raise RemoteError, "Report metadata fields are invalid"
        end

        @property_id = property_id.dup.freeze
        @dimensions = dimensions.dup.freeze
        @metrics = metrics.dup.freeze
        freeze
      end

      def search(query = nil, kind: nil)
        values = fields_for(kind)
        return values.freeze if query.nil?

        validate_query!(query)
        return values.freeze if query.empty?

        needle = query.downcase
        matches = values.select do |field|
          [field.api_name, field.ui_name, field.description, field.category].compact.any? do |value|
            value.downcase.include?(needle)
          end
        end
        matches.freeze
      end

      def to_h
        {
          "property_id" => property_id,
          "dimensions" => dimensions.map(&:to_h),
          "metrics" => metrics.map(&:to_h)
        }
      end

      private

      def fields_for(kind)
        case kind&.to_s
        when nil then dimensions + metrics
        when "dimension" then dimensions
        when "metric" then metrics
        else raise InvalidRequestError, "Field kind must be dimension or metric"
        end
      end

      def validate_query!(value)
        return if value.is_a?(String) && value.length <= 128 && !value.match?(/[\u0000-\u001f\u007f]/)

        raise InvalidRequestError, "Field search must be a printable string of at most 128 characters"
      end
    end

    # Immutable search result with enough context for human and JSON output.
    class FieldList
      attr_reader :property_id, :query, :kind, :fields

      def initialize(property_id:, query:, kind:, fields:)
        @property_id = property_id.dup.freeze
        @query = query&.dup&.freeze
        @kind = kind&.dup&.freeze
        @fields = fields.dup.freeze
        freeze
      end

      def to_h
        {
          "property_id" => property_id,
          "query" => query,
          "kind" => kind,
          "fields" => fields.map(&:to_h)
        }
      end
    end

    # One discoverable built-in or configured report recipe.
    class Recipe < Resources::Value
      fields :name, :kind, :source, :dimensions, :metrics
    end

    # Immutable list of discoverable report recipes.
    class RecipeList
      attr_reader :recipes

      def initialize(recipes:)
        raise ArgumentError, "recipes must contain report recipes" unless recipes.is_a?(Array) && recipes.all?(Recipe)

        @recipes = recipes.dup.freeze
        freeze
      end

      def to_h
        { "recipes" => recipes.map(&:to_h) }
      end
    end

    # Property-aware compatibility result for one immutable report definition.
    class Compatibility
      attr_reader :report_name, :compatible, :dimensions, :metrics

      def initialize(report_name:, dimensions:, metrics:)
        @report_name = validate_name(report_name)
        @dimensions = normalize_entries(dimensions, "dimensions")
        @metrics = normalize_entries(metrics, "metrics")
        @compatible = (@dimensions + @metrics).all? { |entry| entry.fetch("compatibility") == "compatible" }
        freeze
      end

      def to_h
        {
          "report_name" => report_name,
          "compatible" => compatible,
          "dimensions" => dimensions,
          "metrics" => metrics
        }
      end

      private

      def validate_name(value)
        return value.dup.freeze if value.is_a?(String) && Definition::REPORT_NAME.match?(value)

        raise RemoteError, "Compatibility report name is invalid"
      end

      def normalize_entries(values, label)
        valid = values.is_a?(Array) && values.all? do |entry|
          entry.is_a?(Hash) &&
            entry.keys.sort == %w[api_name compatibility] &&
            entry["api_name"].is_a?(String) &&
            entry["compatibility"].is_a?(String)
        end
        raise RemoteError, "Compatibility #{label} are invalid" unless valid

        Canonical.immutable(values)
      end
    end
  end
end
