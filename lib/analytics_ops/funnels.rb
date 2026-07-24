# frozen_string_literal: true

module AnalyticsOps
  # User-defined, aggregate funnels executed through the optional BigQuery adapter.
  module Funnels
    # One named GA4 event in an ordered funnel.
    class Step < Resources::Value
      fields :name, :event_name
    end

    # Immutable definition for an aggregate, ordered BigQuery funnel.
    class Definition
      NAME = /\A[A-Za-z][A-Za-z0-9_]{0,63}\z/
      EVENT_NAME = /\A[A-Za-z][A-Za-z0-9_]{0,39}\z/
      CONTROL = /[\u0000-\u001f\u007f]/

      attr_reader :name, :steps

      def initialize(name:, steps:)
        raise InvalidRequestError, "Funnel name is invalid" unless name.is_a?(String) && NAME.match?(name)
        unless steps.is_a?(Array) && steps.length.between?(2, 10)
          raise InvalidRequestError, "A funnel requires 2 to 10 steps"
        end

        @name = name.dup.freeze
        @steps = steps.map.with_index { |step, index| normalize_step(step, index) }.freeze
        unless @steps.map(&:name).uniq.length == @steps.length
          raise InvalidRequestError, "Funnel step names must be unique"
        end

        freeze
      end

      def to_h
        { "name" => name, "experimental" => true, "steps" => steps.map(&:to_h) }
      end

      private

      def normalize_step(value, index)
        unless value.is_a?(Hash) && value.keys.all?(String) && (value.keys - %w[name event_name]).empty?
          raise InvalidRequestError, "Funnel step #{index + 1} is invalid"
        end

        name = value["name"]
        event_name = value["event_name"]
        unless name.is_a?(String) && !name.empty? && name.length <= 64 && !name.match?(CONTROL)
          raise InvalidRequestError, "Funnel step #{index + 1} name is invalid"
        end
        unless event_name.is_a?(String) && EVENT_NAME.match?(event_name)
          raise InvalidRequestError, "Funnel step #{index + 1} event_name is invalid"
        end

        Step.new(name:, event_name:)
      end
    end
  end
end
