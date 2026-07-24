# frozen_string_literal: true

RSpec.describe "Analytics governance" do
  let(:client) { double("GoogleAdminClient") }
  let(:adapter) { AnalyticsOps::Clients::Admin.new(client:) }

  it "coerces every experimental request shape through the pinned official protobuf contract" do
    require "google/analytics/admin/v1alpha"
    google = Google::Analytics::Admin::V1alpha
    requests = [
      [google::GetEnhancedMeasurementSettingsRequest,
       { name: "properties/123456789/dataStreams/987654321/enhancedMeasurementSettings" }],
      [google::GetDataRedactionSettingsRequest,
       { name: "properties/123456789/dataStreams/987654321/dataRedactionSettings" }],
      [google::GetReportingIdentitySettingsRequest,
       { name: "properties/123456789/reportingIdentitySettings" }],
      [google::GetAttributionSettingsRequest, { name: "properties/123456789/attributionSettings" }],
      [google::ListChannelGroupsRequest, { parent: "properties/123456789", page_size: 200 }],
      [google::ListCalculatedMetricsRequest, { parent: "properties/123456789", page_size: 200 }],
      [google::ListEventCreateRulesRequest,
       { parent: "properties/123456789/dataStreams/987654321", page_size: 200 }],
      [google::ListEventEditRulesRequest,
       { parent: "properties/123456789/dataStreams/987654321", page_size: 200 }],
      [google::ListBigQueryLinksRequest, { parent: "properties/123456789", page_size: 200 }],
      [google::SearchChangeHistoryEventsRequest,
       {
         account: "accounts/100000001",
         property: "properties/123456789",
         earliest_change_time: Time.utc(2026, 7, 1),
         latest_change_time: Time.utc(2026, 7, 2),
         page_size: 10
       }],
      [google::RunAccessReportRequest,
       {
         entity: "properties/123456789",
         dimensions: [{ dimension_name: "accessDateHour" }],
         metrics: [{ metric_name: "dataApiQuotaPropertyTokensConsumed" }],
         date_ranges: [{ start_date: "7daysAgo", end_date: "yesterday" }],
         limit: 100,
         return_entity_quota: true,
         include_all_users: false,
         expand_groups: false
       }]
    ]

    requests.each do |type, request|
      expect { Gapic::Protobuf.coerce(request, to: type) }.not_to raise_error
    end
  end

  it "normalizes broader alpha settings without exposing generated objects" do
    allow(client).to receive(:list_data_streams).and_return([
                                                              {
                                                                name: "properties/123456789/dataStreams/987654321",
                                                                display_name: "Web",
                                                                type: :WEB_DATA_STREAM,
                                                                web_stream_data: { default_uri: "https://example.com", measurement_id: "G-EXAMPLE" }
                                                              }
                                                            ])
    allow(client).to receive(:get_enhanced_measurement_settings).and_return(
      name: "properties/123456789/dataStreams/987654321/enhancedMeasurementSettings",
      stream_enabled: true,
      scrolls_enabled: true
    )
    allow(client).to receive(:get_data_redaction_settings).and_return(
      name: "properties/123456789/dataStreams/987654321/dataRedactionSettings",
      email_redaction_enabled: true,
      query_parameter_redaction_enabled: true,
      query_parameter_keys: ["token"]
    )
    allow(client).to receive(:get_reporting_identity_settings).and_return(
      name: "properties/123456789/reportingIdentitySettings",
      reporting_identity: :BLENDED
    )
    allow(client).to receive(:get_attribution_settings).and_return(
      name: "properties/123456789/attributionSettings",
      reporting_attribution_model: :PAID_AND_ORGANIC_CHANNELS_DATA_DRIVEN
    )
    allow(client).to receive(:list_channel_groups).and_return([
                                                                { name: "properties/123456789/channelGroups/1",
                                                                  display_name: "Primary", primary: true }
                                                              ])
    allow(client).to receive(:list_calculated_metrics).and_return([])
    allow(client).to receive(:list_event_create_rules).and_return([])
    allow(client).to receive(:list_event_edit_rules).and_return([])
    allow(client).to receive(:list_big_query_links).and_return([
                                                                 { name: "properties/123456789/bigQueryLinks/1",
                                                                   project: "projects/example-project" }
                                                               ])

    snapshot = adapter.governance_snapshot("123456789")

    expect(snapshot).to be_a(AnalyticsOps::Governance::Snapshot)
    expect(snapshot.reporting_identity.fetch("reporting_identity")).to eq("blended")
    expect(snapshot.stream_settings.first.data_redaction.fetch("email_redaction_enabled")).to be(true)
    expect(snapshot.channel_groups.first.fetch("display_name")).to eq("Primary")
    expect(snapshot.to_h.to_s).not_to include("Google::")
    expect(client).to have_received(:list_event_create_rules).with(
      parent: "properties/123456789/dataStreams/987654321",
      page_size: 200
    )
  end

  it "returns bounded, de-identified change history and portable aggregate access rows" do
    allow(client).to receive(:list_account_summaries).and_return([
                                                                   {
                                                                     account: "accounts/100000001",
                                                                     display_name: "Example account",
                                                                     property_summaries: [{
                                                                       property: "properties/123456789",
                                                                       display_name: "Example property",
                                                                       parent: "accounts/100000001",
                                                                       property_type: :PROPERTY_TYPE_ORDINARY,
                                                                       can_edit: true
                                                                     }]
                                                                   }
                                                                 ])
    allow(client).to receive(:search_change_history_events).and_return([
                                                                         {
                                                                           id: "1",
                                                                           change_time: Time.utc(2026, 7, 20),
                                                                           actor_type: :USER,
                                                                           user_actor_email: "operator@example.test",
                                                                           changes: [{
                                                                             resource: "properties/123456789",
                                                                             action: :UPDATED
                                                                           }]
                                                                         }
                                                                       ])
    allow(client).to receive(:run_access_report).and_return(
      dimension_headers: [{ dimension_name: "accessDateHour" }],
      metric_headers: [{ metric_name: "dataApiQuotaPropertyTokensConsumed" }],
      rows: [{
        dimension_values: [{ value: "2026072012" }],
        metric_values: [{ value: "12" }]
      }],
      row_count: 1,
      quota: { tokens_per_day: { consumed: 1, remaining: 49_999 } }
    )

    history = adapter.change_history("123456789", limit: 10, days: 7)
    access = adapter.access_report(
      "123456789",
      date_ranges: [{ "start_date" => "7daysAgo", "end_date" => "yesterday" }],
      limit: 100
    )

    expect(history.events.first.fetch("actor_type")).to eq("user")
    expect(history.to_h.to_s).not_to include("operator@example.test")
    expect(access.rows).to eq([
                                { "accessDateHour" => "2026072012", "dataApiQuotaPropertyTokensConsumed" => "12" }
                              ])
    expect(client).to have_received(:search_change_history_events).with(
      hash_including(
        account: "accounts/100000001",
        property: "properties/123456789",
        page_size: 10
      )
    )
    expect(client).to have_received(:run_access_report).with(
      hash_including(
        entity: "properties/123456789",
        dimensions: [{ dimension_name: "accessDateHour" }],
        metrics: [{ metric_name: "dataApiQuotaPropertyTokensConsumed" }],
        include_all_users: false
      )
    )
  end

  it "audits only explicitly configured governance expectations" do
    snapshot = AnalyticsOps::Governance::Snapshot.new(
      property_id: "123456789",
      stream_settings: [
        AnalyticsOps::Governance::StreamSettings.new(
          stream_id: "987654321",
          stream_name: "properties/123456789/dataStreams/987654321",
          enhanced_measurement: { "stream_enabled" => false },
          data_redaction: { "email_redaction_enabled" => false, "query_parameter_redaction_enabled" => true }
        )
      ],
      reporting_identity: { "reporting_identity" => "observed" },
      attribution: {},
      channel_groups: [],
      calculated_metrics: [],
      event_create_rules: [],
      event_edit_rules: [],
      bigquery_links: []
    )
    result = AnalyticsOps::Governance::Auditor.new(
      snapshot:,
      settings: {
        "enhanced_measurement_required" => true,
        "email_redaction_required" => true,
        "reporting_identity" => "blended",
        "bigquery_link_required" => true
      }
    ).call

    expect(result).not_to be_compliant
    expect(result.findings.map(&:code)).to contain_exactly(
      "enhanced_measurement_disabled",
      "email_redaction_disabled",
      "reporting_identity_mismatch",
      "missing_bigquery_link"
    )
  end

  it "reports when stream-level requirements cannot be checked because no web stream exists" do
    snapshot = AnalyticsOps::Governance::Snapshot.new(
      property_id: "123456789",
      stream_settings: [],
      reporting_identity: {},
      attribution: {},
      channel_groups: [],
      calculated_metrics: [],
      event_create_rules: [],
      event_edit_rules: [],
      bigquery_links: []
    )

    result = AnalyticsOps::Governance::Auditor.new(
      snapshot:,
      settings: { "email_redaction_required" => true }
    ).call

    expect(result.findings.map(&:code)).to eq(["missing_web_stream"])
  end

  it "rejects unsanitized change-history and malformed governance values" do
    expect do
      AnalyticsOps::Governance::ChangeHistory.new(
        property_id: "123456789",
        events: [{
          "id" => "1",
          "change_time" => "2026-07-20T00:00:00Z",
          "actor_type" => "user",
          "changes_filtered" => false,
          "user_actor_email" => "operator@example.test",
          "changes" => []
        }]
      )
    end.to raise_error(AnalyticsOps::RemoteError, /Change history/)

    expect do
      AnalyticsOps::Governance::Snapshot.new(
        property_id: "123456789",
        stream_settings: [
          AnalyticsOps::Governance::StreamSettings.new(
            stream_id: "987654321",
            stream_name: "properties/123456789/dataStreams/987654321",
            enhanced_measurement: "invalid",
            data_redaction: {}
          )
        ],
        reporting_identity: {},
        attribution: {},
        channel_groups: [],
        calculated_metrics: [],
        event_create_rules: [],
        event_edit_rules: [],
        bigquery_links: []
      )
    end.to raise_error(AnalyticsOps::RemoteError, /Governance stream/)
  end
end
