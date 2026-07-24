# frozen_string_literal: true

# Validated configuration state.

module AnalyticsOps
  # Validated, immutable desired state for one named profile.
  class DesiredState
    attr_reader :profile, :property_id, :streams, :retention, :key_events,
                :custom_dimensions, :custom_metrics, :manual_requirements,
                :google_signals, :labels, :reports, :health, :funnels,
                :bigquery, :governance

    def initialize(profile:, property_id:, streams:, retention:, key_events:, custom_dimensions:, custom_metrics:,
                   manual_requirements:, google_signals:, labels: {}, reports: {}, health: nil, funnels: {},
                   bigquery: nil, governance: nil)
      @profile = Canonical.immutable(profile)
      @property_id = Canonical.immutable(property_id)
      @streams = Canonical.immutable(streams)
      @retention = Canonical.immutable(retention)
      @key_events = Canonical.immutable(key_events)
      @custom_dimensions = Canonical.immutable(custom_dimensions)
      @custom_metrics = Canonical.immutable(custom_metrics)
      @manual_requirements = Canonical.immutable(manual_requirements)
      @google_signals = Canonical.immutable(google_signals)
      @labels = Canonical.immutable(labels)
      @reports = immutable_values(reports)
      @health = Canonical.immutable(health)
      @funnels = immutable_values(funnels)
      @bigquery = Canonical.immutable(bigquery)
      @governance = Canonical.immutable(governance)
      freeze
    end

    def to_h
      {
        "profile" => profile,
        "property_id" => property_id,
        "streams" => streams,
        "retention" => retention,
        "key_events" => key_events,
        "custom_dimensions" => custom_dimensions,
        "custom_metrics" => custom_metrics,
        "manual_requirements" => manual_requirements,
        "google_signals" => google_signals,
        "labels" => labels,
        "reports" => reports.transform_values(&:to_h),
        "health" => health,
        "funnels" => funnels.transform_values { |value| value.respond_to?(:to_h) ? value.to_h : value },
        "bigquery" => bigquery,
        "governance" => governance
      }
    end

    private

    def immutable_values(value)
      raise ArgumentError, "Expected a Hash" unless value.is_a?(Hash)

      value.each_value do |child|
        raise ArgumentError, "Expected immutable configured values" unless child.frozen?
      end
      value.dup.freeze
    end
  end
end
