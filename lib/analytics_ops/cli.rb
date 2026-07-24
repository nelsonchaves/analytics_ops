# frozen_string_literal: true

require "json"
require "logger"
require "optparse"
require_relative "../analytics_ops"

module AnalyticsOps
  # Command-line consumer of the same public Workspace API available to Ruby callers.
  class CLI
    SUCCESS = 0
    DRIFT = 2
    USAGE_ERROR = 64
    CONFIGURATION_ERROR = 65
    AUTHENTICATION_ERROR = 66
    REMOTE_ERROR = 69
    TIMEOUT_ERROR = 74
    QUOTA_ERROR = 75
    AUTHORIZATION_ERROR = 77
    UNSUPPORTED = 78
    STALE_PLAN = 79
    PARTIAL_APPLY = 80
    INTERRUPTED = 130

    COMMANDS = %w[
      setup connections profiles use properties doctor discover snapshot audit plan apply verify overview report
      realtime portfolio fields reports compatibility health governance changes access raw funnel schema mcp
    ].freeze
    FORMATS = %w[human json csv].freeze
    LOG_LEVELS = %w[debug info warn error].freeze
    NO_ARGUMENT_COMMANDS = %w[
      setup connections profiles properties doctor discover snapshot audit plan verify overview health governance
      changes access schema mcp
      reports
    ].freeze
    CONNECTION_COMMANDS = %w[setup properties discover].freeze
    LOCAL_COMMANDS = %w[connections profiles use mcp].freeze
    CORE_WORKSPACE_COMMANDS = %w[doctor snapshot audit plan apply verify].freeze
    REPORTING_COMMANDS = %w[overview report realtime fields reports compatibility health].freeze

    def self.start(arguments, out: $stdout, err: $stderr, input: $stdin, workspace_loader: nil,
                   connection_loader: nil, service_account_loader: nil, service_account_store: nil,
                   mcp_server_loader: nil, portfolio_loader: nil)
      new(
        arguments,
        out:,
        err:,
        input:,
        workspace_loader:,
        connection_loader:,
        service_account_loader:,
        service_account_store:,
        mcp_server_loader:,
        portfolio_loader:
      ).call
    end

    def initialize(arguments, out:, err:, input:, workspace_loader:, connection_loader:,
                   service_account_loader:, service_account_store:, mcp_server_loader:, portfolio_loader:)
      @arguments = arguments.dup
      @json_requested = json_option_present?(@arguments)
      @out = out
      @err = err
      @input = input
      @workspace_loader = workspace_loader || method(:load_workspace)
      @connection_loader = connection_loader || method(:load_connection)
      @service_account_loader = service_account_loader || ServiceAccount.method(:load)
      @service_account_store = service_account_store
      @mcp_server_loader = mcp_server_loader || method(:load_mcp_server)
      @portfolio_loader = portfolio_loader || method(:load_portfolio)
    end

    def call
      with_error_handling { execute_command }
    end

    private

    def execute_command
      command = @arguments.shift
      if [nil, "help", "--help", "-h"].include?(command)
        raise OptionParser::InvalidArgument, "help does not accept arguments" if @arguments.any?

        return write(@out, help)
      end
      if ["version", "--version", "-v"].include?(command)
        raise OptionParser::InvalidArgument, "version does not accept arguments" if @arguments.any?

        return write(@out, AnalyticsOps::VERSION)
      end

      options = Options.new(@arguments)
      @options = options.values
      options.parse!(command)
      return unknown_command(command) unless COMMANDS.include?(command)

      execute(command)
    end

    def execute(command)
      return render(Configuration::SCHEMA, status: SUCCESS) if command == "schema"
      return dispatch_local(command) if LOCAL_COMMANDS.include?(command)
      return run_portfolio if command == "portfolio"

      profile = resolved_profile
      if CONNECTION_COMMANDS.include?(command)
        service_account = load_service_account(profile:)
        connection = @connection_loader.call(
          service_account:,
          transport: @options.fetch(:transport),
          timeout: @options[:timeout],
          logger: operation_logger
        )
        return dispatch_connection(command, connection, service_account, profile:)
      end

      service_account = load_service_account(profile:)
      workspace = @workspace_loader.call(
        config: @options.fetch(:config),
        profile:,
        service_account:,
        transport: @options.fetch(:transport),
        timeout: @options[:timeout],
        logger: operation_logger
      )
      dispatch(command, workspace)
    end

    def with_error_handling
      yield
    rescue Interrupt
      error_response(Interrupt.new("Interrupted by user"), INTERRUPTED)
    rescue OptionParser::ParseError, ConfirmationRequiredError => error
      error_response(error, USAGE_ERROR)
    rescue ConfigurationError, InvalidPlanError, ConflictError => error
      error_response(error, CONFIGURATION_ERROR)
    rescue AuthenticationError => error
      error_response(error, AUTHENTICATION_ERROR)
    rescue AuthorizationError => error
      error_response(error, AUTHORIZATION_ERROR)
    rescue UnsupportedCapabilityError => error
      error_response(error, UNSUPPORTED)
    rescue StalePlanError => error
      error_response(error, STALE_PLAN)
    rescue PartialApplyError => error
      render_error_result(error, PARTIAL_APPLY)
    rescue QuotaError => error
      error_response(error, QUOTA_ERROR)
    rescue TimeoutError => error
      error_response(error, TIMEOUT_ERROR)
    rescue InvalidRequestError, RemoteError => error
      error_response(error, REMOTE_ERROR)
    end

    def dispatch(command, workspace)
      return dispatch_core(command, workspace) if CORE_WORKSPACE_COMMANDS.include?(command)
      return dispatch_reporting(command, workspace) if REPORTING_COMMANDS.include?(command)

      dispatch_experimental(command, workspace)
    end

    def dispatch_core(command, workspace)
      case command
      when "doctor"
        result = workspace.doctor
        render(result, status: result.success? ? SUCCESS : REMOTE_ERROR)
      when "snapshot"
        render(workspace.snapshot)
      when "audit"
        plan = workspace.audit
        render(plan, status: plan.drift? ? DRIFT : SUCCESS)
      when "plan"
        render_plan(workspace.plan)
      when "apply"
        apply(workspace)
      when "verify"
        verification = workspace.verify
        render(verification, status: verification.converged ? SUCCESS : DRIFT)
      end
    end

    def dispatch_reporting(command, workspace)
      case command
      when "overview"
        render_workspace_overview(workspace)
      when "report"
        render_workspace_report(workspace)
      when "realtime"
        render(workspace.realtime(optional_realtime_name!))
      when "fields"
        render_workspace_fields(workspace)
      when "reports"
        render(workspace.report_recipes)
      when "compatibility"
        render_workspace_compatibility(workspace)
      when "health"
        render_workspace_health(workspace)
      end
    end

    def dispatch_experimental(command, workspace)
      case command
      when "governance"
        result = workspace.governance
        render(result, status: result.compliant? ? SUCCESS : DRIFT)
      when "changes"
        render(workspace.change_history)
      when "access"
        render(workspace.access_report)
      when "raw"
        render_workspace_raw_report(workspace)
      when "funnel"
        render_workspace_funnel(workspace)
      end
    end

    def dispatch_connection(command, connection, service_account, profile:)
      case command
      when "discover"
        render(connection.discover)
      when "properties"
        render_properties(connection.properties)
      when "setup"
        setup(connection, service_account, profile:)
      end
    end

    def render_plan(plan)
      plan.write(@options.fetch(:output)) if @options[:output]
      render(plan)
    end

    def apply(workspace)
      path = required_plan_path!
      saved_plan = Plan.load(path)
      @out.puts(human_plan(saved_plan, detailed: true)) if human? && !@options[:yes]
      confirmed = @options[:yes] || interactive_confirmation?
      render(workspace.apply(saved_plan, confirm: confirmed))
    end

    def required_plan_path!
      raise OptionParser::MissingArgument, "apply requires exactly one PLAN_FILE" unless @arguments.length == 1

      @arguments.first
    end

    def required_report_name!(command)
      raise OptionParser::MissingArgument, "#{command} requires exactly one REPORT_NAME" unless @arguments.length == 1

      @arguments.first
    end

    def optional_realtime_name!
      raise OptionParser::InvalidArgument, "realtime accepts at most one REPORT_NAME" if @arguments.length > 1

      @arguments.first || "realtime_events"
    end

    def interactive_confirmation?
      raise ConfirmationRequiredError, "Non-interactive apply requires --yes" if @options[:noninteractive]

      @out.print "Apply every change in this saved plan? Type `yes` to continue: "
      @out.flush
      answer = @input.gets
      raise ConfirmationRequiredError, "Apply was not confirmed" unless answer&.strip == "yes"

      true
    end

    def load_workspace(config:, profile:, service_account:, transport:, timeout:, logger:)
      Workspace.load(config, profile:, service_account:, transport:, timeout:, logger:)
    end

    def load_connection(service_account:, transport:, timeout:, logger:)
      Connection.new(service_account:, transport:, timeout:, logger:)
    end

    def load_mcp_server(**)
      require_relative "mcp_server"
      MCPServer.new(**)
    end

    def load_portfolio(**)
      Portfolio.new(**)
    end

    def load_service_account(profile:)
      @service_account_loader.call(
        path: @options[:service_account],
        store: service_account_store,
        connection: @options[:connection],
        config: @options.fetch(:config),
        profile:
      )
    end

    def resolved_profile
      return @options.fetch(:profile) if @options.fetch(:profile_explicit)

      service_account_store.selected_profile(config: @options.fetch(:config)) || @options.fetch(:profile)
    end

    def service_account_store
      @service_account_store ||= ServiceAccount::Store.new
    end

    def operation_logger
      @operation_logger ||= Logger.new(@err).tap do |logger|
        logger.level = Logger.const_get(@options.fetch(:log_level).upcase)
        logger.formatter = ->(_severity, _time, _program, message) { "#{message}\n" }
      end
    end

    def render(value, status: SUCCESS)
      presenter.render(value, status:)
    end

    def json(value)
      presenter.json(value)
    end

    def human_plan(plan, detailed: false)
      presenter.human_plan(plan, detailed:)
    end

    def render_properties(accounts)
      presenter.render_properties(accounts)
    end

    def render_error_result(error, status)
      if json?
        @err.write(json("error" => error_payload(error), "result" => error.result))
      else
        @err.puts "#{error_name(error)}: #{Redaction.message(error.message)}"
        @err.write(json(error.result))
      end
      status
    end

    def error_response(error, status)
      if json?
        @err.write(json("error" => error_payload(error)))
      else
        @err.puts "#{error_name(error)}: #{Redaction.message(error.message)}"
      end
      status
    end

    def error_payload(error)
      { "type" => error_name(error), "message" => Redaction.message(error.message) }
    end

    def error_name(error)
      error.class.name.split("::").last
    end

    def human?
      @options&.fetch(:format, "human") == "human"
    end

    def json?
      @json_requested || @options&.fetch(:format, "human") == "json"
    end

    def presenter
      format = json? ? "json" : @options&.fetch(:format, "human") || "human"
      @presenter ||= Presenter.new(out: @out, format:)
    end

    def write(stream, message, status = SUCCESS)
      stream.puts message
      status
    end

    def unknown_command(command)
      if json?
        error = OptionParser::InvalidArgument.new("Unknown command: #{Redaction.message(command)}")
        return error_response(error, USAGE_ERROR)
      end

      @err.puts "Unknown command: #{Redaction.message(command)}"
      write(@err, "Run `analytics-ops help` for available commands.", USAGE_ERROR)
    end

    def json_option_present?(arguments)
      arguments.each_with_index.any? do |argument, index|
        argument == "--json" || argument == "--format=json" || argument == "-fjson" ||
          (%w[--format -f].include?(argument) && arguments[index + 1] == "json")
      end
    end

    def help
      <<~HELP
        Analytics Ops #{AnalyticsOps::VERSION}
        Google Analytics 4 configuration as code and reporting for Ruby and Rails.

        Usage:
          analytics-ops COMMAND [options]

        Start here:
          setup        Connect Google, choose a property, and create configuration
          overview     Show a useful five-section summary for the selected property
          portfolio    Compare totals, reports, or health across configured properties
          properties   List accessible accounts and properties without configuration
          profiles     List saved property profiles
          use NAME     Select a profile and its Google connection
          connections  List saved Google connections

        Read-only commands:
          doctor       Validate local setup and Google API/property access
          discover     List accessible accounts, properties, and streams without configuration
          snapshot     Print normalized remote configuration
          audit        Compare desired and remote state (exit 2 for drift)
          plan         Generate a deterministic plan; use --output to save it
          verify       Prove whether managed state converges
          report NAME  Run a built-in, saved, or one-off custom standard report
          reports      List built-in and saved report recipes
          fields       Search property-aware dimensions and metrics
          compatibility NAME
                       Check whether a report's fields work together
          health       Check traffic, events, data quality, quota, and config drift
          governance   Audit broader GA4 settings (experimental, read-only)
          changes      Read recent GA4 change history (experimental; edit scope)
          access       Read aggregate Data API quota access (experimental)
          raw NAME     Run an optional, cost-capped BigQuery recipe (experimental)
          funnel NAME  Run a configured, aggregate user journey (experimental)
          realtime     Run realtime_events (or pass another realtime recipe)
          schema       Print the version-1 configuration schema
          mcp          Start the strictly read-only AI connection

        Mutation command:
          apply FILE   Apply only a saved, non-stale plan; prompts unless --yes

        Other commands:
          help         Show this help
          version      Print the installed version

        Common options:
          -c, --config PATH          Default: config/analytics_ops.yml
          -p, --profile NAME        Override the selected profile
              --connection NAME     Override the profile's saved Google connection
          -f, --format FORMAT       human, json, or result-only csv
              --json                Shortcut for --format json
              --csv                 Shortcut for --format csv
              --last DAYS           Use the previous number of complete days
              --from DATE           Report start date (use with --to)
              --to DATE             Report end date (use with --from)
              --compare             Include the equally long preceding period
          -o, --output PATH         Save a plan, or a bounded --all CSV report
              --dimension NAME      Repeatable field for report custom
              --metric NAME         Repeatable field for report custom
              --where FIELD=VALUE   Repeatable exact filter for report custom
              --limit ROWS          Row limit for report custom or raw
              --all                 Stream bounded report pages to --output
              --max-rows ROWS       Hard limit for --all (max 1000000)
              --page-size ROWS      Rows per --all request (max 250000)
              --kind KIND           dimension or metric for fields
              --concurrency COUNT   Portfolio workers (1-8)
              --property ID         Select a property without prompting (setup only)
              --service-account PATH Google service-account JSON key (setup only)
              --transport NAME      grpc or rest
              --timeout SECONDS     Positive Google API timeout
              --log-level LEVEL     debug, info, warn, or error
              --yes                 Required for non-interactive apply
              --non-interactive     Never prompt
      HELP
    end
  end
end

require_relative "cli/presenter"
require_relative "cli/options"
require_relative "cli/local_commands"
require_relative "cli/reporting_commands"
require_relative "cli/setup_commands"
