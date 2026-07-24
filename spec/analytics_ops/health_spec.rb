# frozen_string_literal: true

RSpec.describe AnalyticsOps::Health::Runner do
  def report(name, dimensions:, metrics:, rows:, metadata: {})
    AnalyticsOps::Reports::Result.new(
      name:,
      kind: "standard",
      dimension_headers: dimensions,
      metric_headers: metrics,
      rows:,
      row_count: rows.length,
      metadata:
    )
  end

  def saved_plan(findings: [])
    AnalyticsOps::Plan.new(
      profile: "production",
      property_id: "123456789",
      snapshot_fingerprint: "sha256:#{"0" * 64}",
      changes: [],
      findings:
    )
  end

  let(:date_ranges) { AnalyticsOps::Reports::Period.resolve(last_days: 7, compare: true) }

  it "finds traffic drops, poor attribution, missing events, thresholding, and configuration drift" do
    desired = build_desired_state(
      health: AnalyticsOps::Health::DEFAULTS.merge("expected_events" => ["purchase"])
    )
    reports = [
      report(
        "health_totals",
        dimensions: ["dateRange"],
        metrics: %w[activeUsers sessions keyEvents],
        rows: [
          { "dateRange" => "current", "activeUsers" => "8", "sessions" => "10", "keyEvents" => "0" },
          { "dateRange" => "previous", "activeUsers" => "80", "sessions" => "100", "keyEvents" => "10" }
        ],
        metadata: { "subject_to_thresholding" => true }
      ),
      report(
        "health_acquisition",
        dimensions: %w[sessionDefaultChannelGroup dateRange],
        metrics: ["sessions"],
        rows: [
          { "sessionDefaultChannelGroup" => "Unassigned", "dateRange" => "current", "sessions" => "5" }
        ]
      ),
      report(
        "health_events",
        dimensions: %w[eventName dateRange],
        metrics: ["eventCount"],
        rows: [{ "eventName" => "page_view", "dateRange" => "current", "eventCount" => "10" }]
      )
    ]
    drift = AnalyticsOps::Plan::Finding.new(
      severity: "drift",
      code: "manual",
      resource_identity: "property:123456789",
      message: "Review setting"
    )

    result = described_class.new(
      desired_state: desired,
      reports:,
      plan: saved_plan(findings: [drift]),
      date_ranges:
    ).call

    expect(result).not_to be_healthy
    expect(result.findings.map(&:code)).to include(
      "traffic_drop",
      "key_events_drop",
      "high_unassigned",
      "missing_expected_event",
      "thresholded_data",
      "configuration_drift"
    )
    expect(result.to_h.fetch("healthy")).to be(false)
    expect(result).to be_frozen
  end

  it "returns one clear success finding when every deterministic check passes" do
    desired = build_desired_state(health: AnalyticsOps::Health::DEFAULTS.merge("expected_events" => ["page_view"]))
    reports = [
      report(
        "health_totals",
        dimensions: ["dateRange"],
        metrics: %w[activeUsers sessions keyEvents],
        rows: [
          { "dateRange" => "current", "activeUsers" => "20", "sessions" => "25", "keyEvents" => "3" },
          { "dateRange" => "previous", "activeUsers" => "18", "sessions" => "20", "keyEvents" => "2" }
        ]
      ),
      report(
        "health_acquisition",
        dimensions: %w[sessionDefaultChannelGroup dateRange],
        metrics: ["sessions"],
        rows: [{ "sessionDefaultChannelGroup" => "Organic Search", "dateRange" => "current", "sessions" => "25" }]
      ),
      report(
        "health_events",
        dimensions: %w[eventName dateRange],
        metrics: ["eventCount"],
        rows: [{ "eventName" => "page_view", "dateRange" => "current", "eventCount" => "30" }]
      )
    ]

    result = described_class.new(
      desired_state: desired,
      reports:,
      plan: saved_plan,
      date_ranges:
    ).call

    expect(result).to be_healthy
    expect(result.findings.map(&:code)).to eq(["checks_passed"])
  end

  it "does not report zero-percent drops or empty attribution buckets when thresholds are zero" do
    desired = build_desired_state(
      health: AnalyticsOps::Health::DEFAULTS.merge(
        "minimum_sessions" => 0,
        "traffic_drop_percent" => 0.0,
        "key_event_drop_percent" => 0.0,
        "unassigned_percent" => 0.0,
        "not_set_percent" => 0.0
      )
    )
    reports = [
      report(
        "health_totals",
        dimensions: ["dateRange"],
        metrics: %w[activeUsers sessions keyEvents],
        rows: [
          { "dateRange" => "current", "activeUsers" => "10", "sessions" => "10", "keyEvents" => "2" },
          { "dateRange" => "previous", "activeUsers" => "10", "sessions" => "10", "keyEvents" => "2" }
        ]
      ),
      report(
        "health_acquisition",
        dimensions: %w[sessionDefaultChannelGroup dateRange],
        metrics: ["sessions"],
        rows: [{ "sessionDefaultChannelGroup" => "Organic Search", "dateRange" => "current", "sessions" => "10" }]
      ),
      report(
        "health_events",
        dimensions: %w[eventName dateRange],
        metrics: ["eventCount"],
        rows: []
      )
    ]

    result = described_class.new(
      desired_state: desired,
      reports:,
      plan: saved_plan,
      date_ranges:
    ).call

    expect(result).to be_healthy
    expect(result.findings.map(&:code)).to eq(["checks_passed"])
  end
end
