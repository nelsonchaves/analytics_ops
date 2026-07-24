# frozen_string_literal: true

require "analytics_ops/bigquery"

RSpec.describe AnalyticsOps::Clients::BigQuery do
  let(:settings) do
    {
      "project_id" => "example-project",
      "dataset" => "analytics_123456789",
      "location" => "US",
      "maximum_bytes_billed" => 1_000_000,
      "experimental" => true
    }
  end
  let(:client) { double("GoogleBigQueryClient") }
  let(:adapter) { described_class.new(settings:, client:) }
  let(:definition) do
    AnalyticsOps::BigQuery::Definition.new(
      name: "event_counts",
      start_date: Date.new(2026, 7, 1),
      end_date: Date.new(2026, 7, 7),
      limit: 100
    )
  end

  it "dry-runs a fixed recipe, enforces the byte cap, and normalizes bounded rows" do
    updater = Struct.new(:location).new
    dry_job = double("DryJob", bytes_processed: 500_000)
    data = [
      { event_name: "page_view", event_count: 42 },
      { event_name: "purchase", event_count: 3 }
    ]
    query_job = double(
      "QueryJob",
      wait_until_done!: nil,
      failed?: false,
      data:,
      bytes_processed: 480_000
    )
    captured = []
    allow(client).to receive(:query_job) do |sql, **options, &block|
      block&.call(updater)
      captured << [sql, options]
      options.fetch(:dryrun) ? dry_job : query_job
    end

    result = adapter.run(definition)

    expect(captured.length).to eq(2)
    expect(captured.first.first).to include("`example-project.analytics_123456789.events_*`")
    expect(captured.first.last).to include(
      params: { start_suffix: "20260701", end_suffix: "20260707", row_limit: 100 },
      maximum_bytes_billed: 1_000_000,
      standard_sql: true,
      dryrun: true
    )
    expect(captured.last.last.fetch(:dryrun)).to be(false)
    expect(updater.location).to eq("US")
    expect(result.headers).to eq(%w[event_name event_count])
    expect(result.rows.first.fetch("event_count")).to eq(42)
    expect(result.bytes_processed).to eq(480_000)
  end

  it "stops after the dry run when estimated bytes exceed the configured maximum" do
    allow(client).to receive(:query_job).and_return(double("DryJob", bytes_processed: 1_000_001))

    expect { adapter.run(definition) }.to raise_error(AnalyticsOps::QuotaError, /above the configured/)
    expect(client).to have_received(:query_job).once
  end

  it "builds an aggregate sequential funnel without returning user identifiers" do
    funnel = AnalyticsOps::Funnels::Definition.new(
      name: "Checkout",
      steps: [
        { "name" => "Viewed", "event_name" => "view_item" },
        { "name" => "Purchased", "event_name" => "purchase" }
      ]
    )
    dry_job = double("DryJob", bytes_processed: 100)
    final_job = double(
      "FinalJob",
      wait_until_done!: nil,
      failed?: false,
      bytes_processed: 100,
      data: [
        { step: 1, step_name: "Viewed", users: 20, completion_rate: 1.0 },
        { step: 2, step_name: "Purchased", users: 5, completion_rate: 0.25 }
      ]
    )
    calls = []
    allow(client).to receive(:query_job) do |sql, **options|
      calls << [sql, options]
      options.fetch(:dryrun) ? dry_job : final_job
    end

    result = adapter.run_funnel(funnel, start_suffix: "20260701", end_suffix: "20260707")

    expect(calls.first.first).to include("event_timestamp > previous.step_1_at")
    expect(calls.first.last.dig(:params, :event_names)).to eq(%w[view_item purchase])
    expect(calls.first.first).not_to include("SELECT user_pseudo_id\nFROM counts")
    expect(result.name).to eq("funnel_Checkout")
    expect(result.rows.last.fetch("completion_rate")).to eq(0.25)
  end

  it "rejects malformed result rows at the public adapter boundary" do
    expect do
      AnalyticsOps::BigQuery::Result.new(
        name: "event_counts",
        headers: ["event_name"],
        rows: [{ "unexpected" => "page_view" }],
        bytes_processed: 0,
        maximum_bytes_billed: 1_000
      )
    end.to raise_error(AnalyticsOps::RemoteError, /does not match/)

    expect do
      AnalyticsOps::BigQuery::Result.new(
        name: "event_counts",
        headers: [],
        rows: [],
        bytes_processed: 1_001,
        maximum_bytes_billed: 1_000
      )
    end.to raise_error(AnalyticsOps::RemoteError, /byte counts/)
  end

  it "rejects invalid Google Cloud project identifiers before creating a query" do
    invalid = settings.merge("project_id" => "a#{"b" * 30}")

    expect { described_class.new(settings: invalid, client:) }
      .to raise_error(AnalyticsOps::ConfigurationError, /BigQuery configuration/)
  end
end
