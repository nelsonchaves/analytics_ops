# frozen_string_literal: true

module AnalyticsOps
  # Read-only summary across every profile in one Analytics Ops configuration.
  class Portfolio
    # One property/period row in a portfolio summary.
    class Entry < Resources::Value
      fields :profile, :property_id, :period, :active_users, :sessions, :key_events
    end

    # Immutable multi-property report result.
    class Result
      attr_reader :entries, :date_ranges

      def initialize(entries:, date_ranges:)
        unless entries.is_a?(Array) && entries.all?(Entry)
          raise ArgumentError, "entries must contain AnalyticsOps::Portfolio::Entry values"
        end
        raise ArgumentError, "date_ranges must be an array" unless date_ranges.is_a?(Array)

        @entries = entries.dup.freeze
        @date_ranges = Canonical.immutable(date_ranges)
        freeze
      end

      def to_h
        {
          "entries" => entries.map(&:to_h),
          "date_ranges" => date_ranges
        }
      end
    end

    # One independent property result. Failures are isolated to that property.
    class ProfileResult < Resources::Value
      fields :profile, :property_id, :labels, :status, :result, :error
    end

    # Immutable generalized report or health collection across profiles.
    class Collection
      NAME = /\A[a-z][a-z0-9_-]{0,71}\z/

      attr_reader :kind, :name, :entries, :date_ranges

      def initialize(kind:, name:, entries:, date_ranges:)
        unless %w[report health].include?(kind) && name.is_a?(String) && NAME.match?(name) &&
               entries.is_a?(Array) && entries.all?(ProfileResult)
          raise ArgumentError, "Invalid portfolio collection"
        end

        @kind = kind.dup.freeze
        @name = name.dup.freeze
        @entries = entries.dup.freeze
        @date_ranges = Canonical.immutable(date_ranges)
        freeze
      end

      def success?
        entries.all? { |entry| entry.status == "ok" }
      end

      def to_h
        {
          "kind" => kind,
          "name" => name,
          "success" => success?,
          "date_ranges" => date_ranges,
          "entries" => entries.map(&:to_h)
        }
      end
    end

    def initialize(config:, store: ServiceAccount::Store.new, workspace_loader: nil,
                   service_account_loader: nil, transport: :grpc, timeout: nil, logger: nil)
      @config = config
      @store = store
      @workspace_loader = workspace_loader || method(:load_workspace)
      @service_account_loader = service_account_loader || ServiceAccount.method(:load)
      @transport = transport
      @timeout = timeout
      @logger = logger
    end

    def overview(date_ranges: nil)
      document = Configuration.load(@config)
      definition = Reports::Catalog.overview.first
      definition = definition.with_date_ranges(date_ranges) if date_ranges
      entries = document.profiles.sort.flat_map do |profile, desired_state|
        report = workspace(profile).report(definition)
        report_entries(profile, desired_state.property_id, report)
      end
      Result.new(entries:, date_ranges: definition.date_ranges)
    end

    def report(name, date_ranges: nil, concurrency: 4)
      collect(kind: "report", name: name.to_s, date_ranges:, concurrency:) do |target|
        result = date_ranges ? target.report(name, date_ranges:) : target.report(name)
        result.to_h
      end
    end

    def health(date_ranges: nil, concurrency: 4)
      collect(kind: "health", name: "health", date_ranges:, concurrency:) do |target|
        result = date_ranges ? target.health(date_ranges:) : target.health
        result.to_h
      end
    end

    private

    def collect(kind:, name:, date_ranges:, concurrency:)
      unless name.is_a?(String) && Collection::NAME.match?(name)
        raise InvalidRequestError, "Portfolio report name is invalid"
      end
      unless concurrency.is_a?(Integer) && concurrency.between?(1, 8)
        raise InvalidRequestError, "Portfolio concurrency must be between 1 and 8"
      end

      profiles = Configuration.load(@config).profiles.sort
      queue = Queue.new
      profiles.each_with_index { |(profile, desired_state), index| queue << [index, profile, desired_state] }
      entries = Array.new(profiles.length)
      workers = [concurrency, profiles.length].min.times.map do
        Thread.new do
          loop do
            index, profile, desired_state = queue.pop(true)
            entries[index] = collect_profile(profile, desired_state) { yield workspace(profile) }
          rescue ThreadError
            break
          end
        end
      end
      workers.each(&:join)
      Collection.new(kind:, name:, entries:, date_ranges: date_ranges || [])
    end

    def collect_profile(profile, desired_state)
      payload = yield
      ProfileResult.new(
        profile:,
        property_id: desired_state.property_id,
        labels: desired_state.labels,
        status: "ok",
        result: payload,
        error: nil
      )
    rescue AnalyticsOps::Error => error
      ProfileResult.new(
        profile:,
        property_id: desired_state.property_id,
        labels: desired_state.labels,
        status: "error",
        result: nil,
        error: {
          "type" => error.class.name.split("::").last,
          "message" => Redaction.message(error.message)
        }
      )
    rescue StandardError => error
      SafeLogging.write(@logger, :error, "portfolio_profile_error", "type" => error.class.name, "profile" => profile)
      ProfileResult.new(
        profile:,
        property_id: desired_state.property_id,
        labels: desired_state.labels,
        status: "error",
        result: nil,
        error: {
          "type" => "InternalError",
          "message" => "Analytics Ops could not complete this read-only profile request"
        }
      )
    end

    def workspace(profile)
      service_account = @service_account_loader.call(
        store: @store,
        connection: nil,
        config: @config,
        profile:
      )
      @workspace_loader.call(
        config: @config,
        profile:,
        service_account:,
        transport: @transport,
        timeout: @timeout,
        logger: @logger
      )
    end

    def load_workspace(config:, profile:, service_account:, transport:, timeout:, logger:)
      Workspace.load(config, profile:, service_account:, transport:, timeout:, logger:)
    end

    def report_entries(profile, property_id, report)
      unless report.is_a?(Reports::Result) &&
             report.metric_headers == %w[activeUsers sessions keyEvents] &&
             [[], ["dateRange"]].include?(report.dimension_headers)
        raise RemoteError, "Portfolio report returned an unexpected shape"
      end

      rows = report.rows
      rows = [{ "activeUsers" => "0", "sessions" => "0", "keyEvents" => "0" }] if rows.empty?
      rows.map do |row|
        Entry.new(
          profile:,
          property_id:,
          period: row.fetch("dateRange", "current"),
          active_users: row.fetch("activeUsers"),
          sessions: row.fetch("sessions"),
          key_events: row.fetch("keyEvents")
        )
      end
    end
  end
end
