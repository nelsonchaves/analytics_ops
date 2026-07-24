# frozen_string_literal: true

# Primary plain-Ruby API.

require "time"

module AnalyticsOps
  # Primary Ruby API. Loading a workspace validates local data but performs no network calls.
  class Workspace
    MAX_EXPORT_ROWS = 1_000_000
    DEFAULT_PAGE_SIZE = 100_000
    # Immutable convergence result returned by verify.
    class Verification
      attr_reader :converged, :plan

      def initialize(plan:)
        @plan = plan
        @converged = !plan.drift?
        freeze
      end

      def to_h
        { "converged" => converged, "plan" => plan.to_h }
      end
    end

    # Immutable health-check collection returned by doctor.
    class DoctorResult
      attr_reader :checks

      def initialize(checks:)
        @checks = Canonical.immutable(checks)
        freeze
      end

      def success?
        checks.none? { |check| check.fetch("status") == "error" }
      end

      def to_h
        { "success" => success?, "checks" => checks }
      end
    end

    attr_reader :desired_state

    def self.load(path, profile:, environment: ENV, admin: nil, data: nil, bigquery: nil, service_account: nil,
                  transport: :grpc, timeout: nil, logger: nil)
      document = Configuration.load(path, environment:)
      new(
        desired_state: document.profile(profile),
        admin:,
        data:,
        bigquery:,
        service_account:,
        transport:,
        timeout:,
        logger:
      )
    end

    def initialize(desired_state:, admin: nil, data: nil, bigquery: nil, service_account: nil,
                   transport: :grpc, timeout: nil, logger: nil)
      unless service_account.nil? || service_account.is_a?(ServiceAccount)
        raise ConfigurationError, "service_account must be an AnalyticsOps::ServiceAccount"
      end

      @desired_state = desired_state
      @admin = admin
      @injected_admin = admin
      @data = data
      @bigquery = bigquery
      @service_account = service_account
      @transport = transport
      @timeout = timeout
      @logger = logger
    end

    def discover
      admin.discover
    end

    def snapshot
      admin.snapshot(desired_state.property_id)
    end

    def audit
      plan
    end

    def plan
      Planner.new(desired_state:, snapshot:).call
    end

    def apply(plan_or_path, confirm: false)
      saved_plan = plan_or_path.is_a?(Plan) ? plan_or_path : Plan.load(plan_or_path)
      validate_plan_target!(saved_plan)
      Applier.new(admin: edit_admin).call(saved_plan, confirm:)
    end

    def verify
      Verification.new(plan:)
    end

    def report(name_or_definition, date_ranges: nil)
      definition, custom = resolved_report_definition(name_or_definition, kind: "standard")
      definition = definition.with_date_ranges(date_ranges) if date_ranges
      validate_report_definition(definition) if custom
      data.run(desired_state.property_id, definition)
    end

    def realtime(name_or_definition = "realtime_events")
      definition, custom = resolved_report_definition(name_or_definition, kind: "realtime")
      validate_report_definition(definition) if custom
      data.run(desired_state.property_id, definition)
    end

    def report_metadata(query: nil, kind: nil)
      fields = data.metadata(desired_state.property_id).search(query, kind:)
      Reports::FieldList.new(property_id: desired_state.property_id, query:, kind: kind&.to_s, fields:)
    end

    def report_recipes
      built_in = Reports::Catalog.names.map do |name|
        definition = Reports::Catalog.fetch(name)
        Reports::Recipe.new(
          name:,
          kind: definition.kind,
          source: "built_in",
          dimensions: definition.dimensions,
          metrics: definition.metrics
        )
      end
      configured = desired_state.reports.map do |name, definition|
        Reports::Recipe.new(
          name:,
          kind: definition.kind,
          source: "configuration",
          dimensions: definition.dimensions,
          metrics: definition.metrics
        )
      end
      Reports::RecipeList.new(recipes: (built_in + configured).sort_by { |recipe| [recipe.name, recipe.source] })
    end

    def report_compatibility(name_or_definition)
      definition, = resolved_report_definition(name_or_definition, kind: "standard")
      validate_report_fields!(definition)
      data.check_compatibility(desired_state.property_id, definition)
    end

    def each_report_page(name_or_definition, date_ranges: nil, page_size: DEFAULT_PAGE_SIZE,
                         max_rows: MAX_EXPORT_ROWS)
      return enum_for(__method__, name_or_definition, date_ranges:, page_size:, max_rows:) unless block_given?

      definition, custom = resolved_report_definition(name_or_definition, kind: "standard")
      definition = definition.with_date_ranges(date_ranges) if date_ranges
      validate_report_definition(definition) if custom
      page_size = bounded_integer(page_size, "page_size", maximum: Reports::Definition::MAX_STANDARD_LIMIT)
      max_rows = bounded_integer(max_rows, "max_rows", maximum: MAX_EXPORT_ROWS)

      offset = definition.offset
      ending_offset = offset + max_rows
      while offset < ending_offset
        requested = [page_size, ending_offset - offset].min
        result = data.run(
          desired_state.property_id,
          definition.with_pagination(offset:, limit: requested)
        )
        yield result
        returned = result.rows.length
        break if returned.zero? || offset + returned >= result.row_count

        offset += returned
      end
    end

    def export_report(name_or_definition, path:, date_ranges: nil, page_size: DEFAULT_PAGE_SIZE,
                      max_rows: MAX_EXPORT_ROWS)
      pages = each_report_page(name_or_definition, date_ranges:, page_size:, max_rows:)
      Reports::CSVExport.write(path, pages)
    end

    def overview(date_ranges: nil)
      definitions = Reports::Catalog.overview
      definitions = definitions.map { |definition| definition.with_date_ranges(date_ranges) }.freeze if date_ranges
      reports = data.batch(desired_state.property_id, definitions)
      Reports::OverviewResult.new(property_id: desired_state.property_id, reports:)
    end

    def health(date_ranges: nil)
      ranges = date_ranges || Reports::Period.resolve(last_days: Reports::Period::DEFAULT_DAYS, compare: true)
      Health.validate_date_ranges!(ranges)
      definitions = Health::Definitions.for(ranges)
      reports = data.batch(desired_state.property_id, definitions)
      current_snapshot = snapshot
      current_plan = Planner.new(desired_state:, snapshot: current_snapshot).call
      Health::Runner.new(
        desired_state:,
        reports:,
        plan: current_plan,
        date_ranges: ranges
      ).call
    end

    def governance
      remote = admin.governance_snapshot(desired_state.property_id)
      Governance::Auditor.new(snapshot: remote, settings: desired_state.governance).call
    end

    def change_history(limit: 100, days: 30)
      edit_admin.change_history(desired_state.property_id, limit:, days:)
    end

    def access_report(date_ranges: nil, limit: 1_000)
      ranges = date_ranges || Reports::Period.resolve(last_days: Reports::Period::DEFAULT_DAYS, compare: false)
      admin.access_report(desired_state.property_id, date_ranges: ranges, limit:)
    end

    def raw_report(name, date_ranges: nil, limit: 1_000)
      settings = desired_state.bigquery
      unless settings
        raise ConfigurationError,
              "BigQuery is not configured for this profile; see docs/bigquery.md"
      end
      ranges = date_ranges || Reports::Period.resolve(last_days: Reports::Period::DEFAULT_DAYS, compare: false)
      definition = BigQuery::Definition.from_date_ranges(name, ranges, limit:)
      bigquery_client.run(definition)
    end

    def funnel(name, date_ranges: nil)
      definition = desired_state.funnels.fetch(name.to_s) do
        available = desired_state.funnels.keys.sort.join(", ")
        raise InvalidRequestError, "Unknown funnel #{name.inspect}; available funnels: #{available}"
      end
      unless desired_state.bigquery
        raise UnsupportedCapabilityError,
              "Funnel reports currently require the optional BigQuery configuration"
      end
      ranges = date_ranges || Reports::Period.resolve(last_days: Reports::Period::DEFAULT_DAYS, compare: false)
      dates = BigQuery::Definition.from_date_ranges("event_counts", ranges, limit: 1)
      bigquery_client.run_funnel(
        definition,
        start_suffix: dates.start_suffix,
        end_suffix: dates.end_suffix
      )
    end

    def doctor
      remote = snapshot
      checks = [
        { "name" => "configuration", "status" => "ok", "detail" => "Profile #{desired_state.profile} is valid" },
        { "name" => "credentials", "status" => "ok",
          "detail" => "Google accepted the configured service-account credentials" },
        { "name" => "admin_api", "status" => "ok", "detail" => "Admin API read succeeded" },
        { "name" => "property_access", "status" => "ok", "detail" => "Read properties/#{remote.property_id}" }
      ]
      checks.concat(credential_file_checks)
      checks.concat(compatibility_checks)
      checks << clock_check
      checks << edit_capability_check
      data.run(desired_state.property_id, doctor_report_definition)
      checks << { "name" => "data_api", "status" => "ok", "detail" => "Data API read succeeded" }
      checks << {
        "name" => "credential_scope",
        "status" => "ok",
        "detail" => "This read-only command uses the Analytics read-only scope"
      }
      admin.capabilities.each do |name, available|
        checks << {
          "name" => name,
          "status" => available ? "ok" : "unsupported",
          "detail" => available ? "Installed client exposes this capability" : "Installed client lacks this capability"
        }
      end
      DoctorResult.new(checks:)
    end

    private

    def admin
      @admin ||= Clients::Admin.new(
        service_account:,
        access: :read,
        transport: @transport,
        timeout: @timeout,
        logger: @logger
      )
    end

    def data
      @data ||= Clients::Data.new(
        service_account:,
        transport: @transport,
        timeout: @timeout,
        logger: @logger
      )
    end

    def edit_admin
      return @injected_admin if @injected_admin

      @edit_admin ||= Clients::Admin.new(
        service_account:,
        access: :edit,
        transport: @transport,
        timeout: @timeout,
        logger: @logger
      )
    end

    def bigquery_client
      return @bigquery if @bigquery

      require_relative "bigquery"
      @bigquery = Clients::BigQuery.new(
        settings: desired_state.bigquery,
        service_account:,
        timeout: @timeout,
        logger: @logger
      )
    end

    def service_account
      @service_account ||= ServiceAccount.load
    end

    def compatibility_checks
      [admin.compatibility, data.compatibility].map do |details|
        {
          "name" => details.fetch("package"),
          "status" => details.fetch("supported") ? "ok" : "unsupported",
          "detail" => "Installed #{details.fetch("version")}; supported #{details.fetch("requirement")}; " \
                      "transport #{details.fetch("transport")}"
        }
      end
    end

    def credential_file_checks
      return [] unless @service_account

      warnings = @service_account.security_warnings
      if warnings.empty?
        return [{
          "name" => "credential_file_security",
          "status" => "ok",
          "detail" => "Service-account key permissions and storage location look safe"
        }]
      end

      warnings.each_with_index.map do |warning, index|
        {
          "name" => "credential_file_security_#{index + 1}",
          "status" => "warning",
          "detail" => warning
        }
      end
    end

    def clock_check
      now = Time.now.utc
      plausible = now.year.between?(2024, 2100)
      {
        "name" => "local_clock",
        "status" => plausible ? "ok" : "error",
        "detail" => plausible ? "Local UTC clock is plausible: #{now.iso8601}" : "Local UTC clock is implausible"
      }
    end

    def edit_capability_check
      access = admin.property_access(desired_state.property_id)
      case access.can_edit
      when true
        { "name" => "edit_capability", "status" => "ok", "detail" => "Account summary reports edit access" }
      when false
        { "name" => "edit_capability", "status" => "warning", "detail" => "Account summary reports read-only access" }
      else
        { "name" => "edit_capability", "status" => "unknown", "detail" => "Google did not report edit capability" }
      end
    end

    def doctor_report_definition
      Reports::Definition.new(
        name: "doctor_connectivity",
        kind: "standard",
        dimensions: ["eventName"],
        metrics: ["eventCount"],
        date_ranges: [{ "start_date" => "yesterday", "end_date" => "yesterday" }],
        limit: 1
      )
    end

    def resolved_report_definition(name_or_definition, kind:)
      custom = false
      definition = if name_or_definition.is_a?(Reports::Definition)
                     custom = true
                     name_or_definition
                   elsif desired_state.reports.key?(name_or_definition.to_s)
                     custom = true
                     desired_state.reports.fetch(name_or_definition.to_s)
                   else
                     Reports::Catalog.fetch(name_or_definition, kind:)
                   end
      unless definition.kind == kind
        raise InvalidRequestError, "Report #{definition.name} is #{definition.kind}, not #{kind}"
      end

      [definition, custom]
    end

    def validate_report_definition(definition)
      validate_report_fields!(definition)
      return if definition.realtime?

      compatibility = data.check_compatibility(desired_state.property_id, definition)
      return if compatibility.compatible

      incompatible = (compatibility.dimensions + compatibility.metrics).reject do |entry|
        entry.fetch("compatibility") == "compatible"
      end
      names = incompatible.map { |entry| entry.fetch("api_name") }.join(", ")
      raise InvalidRequestError, "Report fields are not compatible for this property: #{names}"
    end

    def validate_report_fields!(definition)
      metadata = data.metadata(desired_state.property_id)
      available_dimensions = metadata.dimensions.map(&:api_name)
      available_metrics = metadata.metrics.map(&:api_name)
      missing_dimensions = definition.dimensions - available_dimensions
      missing_metrics = definition.metrics - available_metrics
      return if missing_dimensions.empty? && missing_metrics.empty?

      missing = (missing_dimensions + missing_metrics).join(", ")
      raise InvalidRequestError, "Unknown report fields for this property: #{missing}"
    end

    def bounded_integer(value, label, maximum:)
      return value if value.is_a?(Integer) && value.between?(1, maximum)

      raise InvalidRequestError, "#{label} must be between 1 and #{maximum}"
    end

    def validate_plan_target!(saved_plan)
      unless saved_plan.profile == desired_state.profile
        raise InvalidPlanError,
              "Plan profile #{saved_plan.profile.inspect} does not match #{desired_state.profile.inspect}"
      end
      return if saved_plan.property_id == desired_state.property_id

      raise InvalidPlanError, "Plan property #{saved_plan.property_id} does not match configured property"
    end
  end
end
