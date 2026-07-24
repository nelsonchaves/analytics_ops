# frozen_string_literal: true

require "tempfile"

RSpec.describe "advanced Analytics Ops configuration" do
  def load_yaml(source)
    Tempfile.create(["analytics-ops-advanced", ".yml"]) do |file|
      file.write(source)
      file.flush
      return AnalyticsOps::Configuration.load(file.path)
    end
  end

  let(:source) do
    <<~YAML
      version: 1
      profiles:
        production:
          property_id: "123456789"
          labels:
            client: Example
            region: west
          reports:
            engaged_events:
              dimensions: [eventName, country]
              metrics: [eventCount, totalUsers]
              dimension_filter:
                and:
                  - field: country
                    in_list: [US, CA]
                  - field: eventName
                    match_type: contains
                    value: completed
              metric_filter:
                field: eventCount
                between: [1, 1000]
              limit: 500
          health:
            expected_events: [page_view, purchase]
            traffic_drop_percent: 40
            minimum_sessions: 5
          governance:
            experimental: true
            enhanced_measurement_required: true
            email_redaction_required: true
            reporting_identity: blended
            expected_channel_groups: [Primary]
          bigquery:
            experimental: true
            project_id: example-project
            dataset: analytics_123456789
            location: US
            maximum_bytes_billed: 1000000000
          funnels:
            checkout:
              experimental: true
              steps:
                - name: Product viewed
                  event_name: view_item
                - name: Purchase completed
                  event_name: purchase
    YAML
  end

  it "loads labels, saved reports, health policy, governance, BigQuery, and funnels immutably" do
    desired = load_yaml(source).profile("production")

    expect(desired.labels).to eq("client" => "Example", "region" => "west")
    expect(desired.reports.fetch("engaged_events")).to be_a(AnalyticsOps::Reports::Definition)
    expect(desired.reports.fetch("engaged_events").dimension_filter).to have_key("and")
    expect(desired.health.fetch("key_event_drop_percent")).to eq(50.0)
    expect(desired.governance.fetch("reporting_identity")).to eq("blended")
    expect(desired.bigquery.fetch("maximum_bytes_billed")).to eq(1_000_000_000)
    expect(desired.funnels.fetch("checkout").steps.map(&:event_name)).to eq(%w[view_item purchase])
    expect(desired.to_h.fetch("reports").fetch("engaged_events").fetch("limit")).to eq(500)
    expect(desired).to be_frozen
  end

  it "fails closed for missing experimental acknowledgements and malformed advanced values" do
    expect { load_yaml(source.sub("governance:\n      experimental: true", "governance:\n      experimental: false")) }
      .to raise_error(AnalyticsOps::ConfigurationError, /experimental must be true/)
    expect { load_yaml(source.sub("maximum_bytes_billed: 1000000000", "maximum_bytes_billed: 0")) }
      .to raise_error(AnalyticsOps::ConfigurationError, /between 1/)
    expect { load_yaml(source.sub("event_name: purchase", "event_name: bad-event")) }
      .to raise_error(AnalyticsOps::ConfigurationError, /event_name/)
    expect { load_yaml(source.sub("metrics: [eventCount, totalUsers]", "metrics: []")) }
      .to raise_error(AnalyticsOps::ConfigurationError, /metrics/)
    expect do
      load_yaml(source.sub("project_id: example-project", "project_id: a#{"b" * 30}"))
    end.to raise_error(AnalyticsOps::ConfigurationError, /project_id/)
  end
end
