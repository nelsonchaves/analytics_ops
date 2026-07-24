# frozen_string_literal: true

module AnalyticsOps
  module Clients
    # Strictly normalizes generated Google resource values into gem-owned data.
    module AdminResourceNormalization
      private

      def resource_hash(value)
        raw = value.respond_to?(:to_h) ? value.to_h : value
        normalized_remote_value(raw, depth: 0)
      end

      def normalized_remote_value(value, depth:)
        raise RemoteError, "Google Admin API returned an excessively nested resource" if depth > 16

        case value
        when Hash then normalize_remote_hash(value, depth)
        when Array then normalize_remote_array(value, depth)
        when String then remote_string(value, "resource value")
        when Symbol then normalize_enum(value)
        when Integer, TrueClass, FalseClass, NilClass then value
        when Float then normalize_remote_float(value)
        else normalize_remote_object(value, depth)
        end
      end

      def normalize_remote_hash(value, depth)
        raise RemoteError, "Google Admin API returned an oversized resource" if value.length > 1_000

        value.to_h do |key, child|
          name = key.to_s
          unless name.match?(/\A[a-zA-Z][a-zA-Z0-9_]{0,127}\z/)
            raise RemoteError, "Google Admin API returned an invalid resource field"
          end

          [name, normalized_remote_value(child, depth: depth + 1)]
        end
      end

      def normalize_remote_array(value, depth)
        raise RemoteError, "Google Admin API returned an oversized resource array" if value.length > 10_000

        value.map { |child| normalized_remote_value(child, depth: depth + 1) }
      end

      def normalize_remote_float(value)
        raise RemoteError, "Google Admin API returned a non-finite resource value" unless value.finite?

        value
      end

      def normalize_remote_object(value, depth)
        return value.to_time.utc.iso8601(9) if value.respond_to?(:to_time)
        return normalized_remote_value(value.to_h, depth: depth + 1) if value.respond_to?(:to_h)

        raise RemoteError, "Google Admin API returned an unsupported resource value"
      end
    end
  end
end
