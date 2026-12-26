require 'json'
require 'open3'
require 'openssl'
require 'smart_proxy_openbolt/executor'
require 'smart_proxy_openbolt/error'

module Proxy::OpenBolt
  extend ::Proxy::Util
  extend ::Proxy::Log

  TRANSPORTS = ['ssh', 'winrm', 'choria'].freeze
  # The key should be exactly the flag name passed to OpenBolt
  # Type must be :boolean, :string, or an array of acceptable string values
  # Transport must be an array of transport types it applies to. This is
  #   used to filter the openbolt options in the UI to only those relevant
  # Defaults set here are in case the UI does not send any information for
  #   the key, and should only be present if this value is required
  # Sensitive should be set to true in order to redact the value from logs
  OPENBOLT_OPTIONS = {
    'transport' => {
      :type => TRANSPORTS,
      :transport => TRANSPORTS,
      :default => 'ssh',
      :sensitive => false,
      :description => 'The transport method to use for connecting to target hosts.',
    },
    'log-level' => {
      :type => ['error', 'warning', 'info', 'debug', 'trace'],
      :transport => ['ssh', 'winrm', 'choria'],
      :sensitive => false,
      :description => 'Set the log level during OpenBolt execution.',
    },
    'verbose' => {
      :type => :boolean,
      :transport => ['ssh', 'winrm', 'choria'],
      :sensitive => false,
      :description => 'Run the OpenBolt command with the --verbose flag. This prints additional information during OpenBolt execution and will print any out::verbose plan statements.',
    },
    'noop' => {
      :type => :boolean,
      :transport => ['ssh', 'winrm', 'choria'],
      :sensitive => false,
      :description => 'Run the OpenBolt command with the --noop flag, which will make no changes to the target host.',
    },
    'tmpdir' => {
      :type => :string,
      :transport => ['ssh', 'winrm', 'choria'],
      :sensitive => false,
      :description => 'Directory to use for temporary files on target hosts during OpenBolt execution.',
    },
    'user' => {
      :type => :string,
      :transport => ['ssh', 'winrm'],
      :sensitive => false,
      :description => 'Username used for SSH or WinRM authentication.',
    },
    'password' => {
      :type => :string,
      :transport => ['ssh', 'winrm'],
      :sensitive => true,
      :description => 'Password used for SSH or WinRM authentication.',
    },
    'host-key-check' => {
      :type => :boolean,
      :transport => ['ssh'],
      :sensitive => false,
      :description => 'When enabled, perform host key verification when connecting to targets over SSH.',
    },
    'private-key' => {
      :type => :string,
      :transport => ['ssh'],
      :sensitive => false,
      :description => 'Path on the smart proxy host to the private key used for SSH authentication. This key must be readable by the foreman-proxy user.',
    },
    'run-as' => {
      :type => :string,
      :transport => ['ssh'],
      :sensitive => false,
      :description => 'The user to run commands as on the target host. This requires that the user specified in the "user" option has permission to run commands as this user.',
    },
    'sudo-password' => {
      :type => :string,
      :transport => ['ssh'],
      :sensitive => true,
      :description => 'Password used for privilege escalation when using SSH.',
    },
    'ssl' => {
      :type => :boolean,
      :transport => ['winrm'],
      :sensitive => false,
      :description => 'Use SSL when connecting to hosts via WinRM.',
    },
    'ssl-verify' => {
      :type => :boolean,
      :transport => ['winrm'],
      :sensitive => false,
      :description => 'Verify remote host SSL certificate when connecting to hosts via WinRM.',
    },
    'choria-task-agent' => {
      :type => ['bolt_tasks', 'shell'],
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Choria agent used to execute tasks on target nodes. "bolt_tasks" runs tasks via the Choria bolt_tasks agent and "shell" runs them via the shell agent. Defaults to "bolt_tasks" when not specified.',
    },
    'choria-config-file' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Path on the smart proxy host to the Choria client configuration file. This file must be readable by the foreman-proxy user. When blank, the proxy uses a built-in default.',
    },
    'choria-mcollective-certname' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Override the MCollective certname for Choria client identity. When blank, the proxy derives this automatically from the SSL certificate.',
    },
    'choria-ssl-ca' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Path on the smart proxy host to the CA certificate used to verify Choria brokers and peers. This file must be readable by the foreman-proxy user. Must be provided together with choria-ssl-cert and choria-ssl-key.',
    },
    'choria-ssl-cert' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Path on the smart proxy host to the client SSL certificate used to authenticate with Choria. This file must be readable by the foreman-proxy user. Must be provided together with choria-ssl-ca and choria-ssl-key.',
    },
    'choria-ssl-key' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Path on the smart proxy host to the client SSL private key used to authenticate with Choria. This key must be readable by the foreman-proxy user. Must be provided together with choria-ssl-ca and choria-ssl-cert.',
    },
    'choria-collective' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Choria collective to route messages through.',
    },
    'choria-puppet-environment' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Puppet environment reported to the Choria agent when executing tasks. Defaults to "production" when not specified. Typically matches the proxy\'s environment_path setting.',
    },
    'choria-rpc-timeout' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Timeout in seconds for individual Choria RPC calls. Defaults to 30 when not specified.',
    },
    'choria-task-timeout' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Timeout in seconds for a Choria task to complete on a target node. Defaults to 300 when not specified.',
    },
    'choria-command-timeout' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Timeout in seconds for a Choria shell command to complete on a target node. Defaults to 60 when not specified.',
    },
    'choria-brokers' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Comma-separated list of Choria broker addresses in host or host:port format (e.g. broker1:4222,broker2:4222). Port defaults to 4222 if omitted.',
    },
    'choria-broker-timeout' => {
      :type => :string,
      :transport => ['choria'],
      :sensitive => false,
      :description => 'Timeout in seconds for establishing a connection to a Choria broker.',
    },
  }.freeze
  SORTED_OPTIONS = OPENBOLT_OPTIONS.sort.to_h.freeze

  @mutex = Mutex.new

  class << self
    def openbolt_options
      SORTED_OPTIONS
    end

    def executor
      @executor ||= Executor.instance
    end

    def validate_job_id!(id)
      return if /\A[a-f0-9-]+\z/i.match?(id)
      raise Error.new(message: 'Invalid job ID format')
    end

    def result_file_path(id)
      File.join(Plugin.settings.log_dir, "#{id}.json")
    end

    # /tasks or /tasks/reload
    def tasks(reload: false)
      # If we need to reload, only one instance of the reload
      # should happen at once. Make others wait until it is
      # finished.
      @mutex.synchronize do
        @tasks = nil if reload
        @tasks || reload_tasks
      end
    end

    def reload_tasks
      @tasks = load_definitions('task') do |name, shown|
        metadata = shown['metadata']
        if metadata.nil?
          raise Error.new(
            message: "Invalid metadata found for task #{name}"
          )
        end

        {
          'description' => metadata['description'] || '',
          'parameters'  => metadata['parameters'] || {},
        }
      end
    end

    # Loads all definitions of a kind, such as 'task'. The block gets each name
    # with the output of its show command, and returns the definition, or nil
    # to leave the name out.
    def load_definitions(kind)
      # Get a list of all names
      command = ['bolt', kind, 'show',
                 '--project', Plugin.settings.environment_path,
                 '--format', 'json']
      parsed = openbolt_json(command)
      entries = parsed["#{kind}s"]
      unless entries.is_a?(Array)
        raise Error.new(
          message: "Unexpected output from 'bolt #{kind} show': expected '#{kind}s' to be an array, got #{entries.class}."
        )
      end

      # Get the definition for each name
      entries.to_h do |entry|
        name = entry[0]
        command = ['bolt', kind, 'show', name,
                   '--project', Plugin.settings.environment_path,
                   '--format', 'json']
        [name, yield(name, openbolt_json(command))]
      end.compact
    end

    # Normalize options and parameters, since the UI may send unspecified options as empty strings
    def normalize_values(hash)
      return {} unless hash.is_a?(Hash)
      hash.transform_values do |value|
        if value.is_a?(String)
          value = value.strip
          value = nil if value.empty?
        elsif value.is_a?(Array)
          value = value.map { |v| v.is_a?(String) ? v.strip : v }
          value = nil if value.empty?
        end
        value
      end.compact
    end

    # /launch/task
    def launch_task(data)
      ### Validation ###
      unless data.is_a?(Hash)
        raise Error.new(message: 'Data passed in to launch_task function is not a hash. This is most likely a bug in the smart_proxy_openbolt plugin. Please file an issue with the maintainers.')
      end
      check_launch_fields(data, ['name', 'parameters', 'targets', 'options'])
      name = data['name']
      params = data['parameters'] || {}
      targets = data['targets']
      options = data['options'] || {}

      logger.info("Task: #{name}")
      logger.info("Parameters: #{params.inspect}")
      logger.info("Targets: #{targets.inspect}")
      logger.info("Options: #{scrub(options, options.inspect)}")

      # Validate name
      raise Error.new(message: "You must provide a value for 'name'.") unless name.is_a?(String) && !name.empty?
      definition = find_definition('Task', name, tasks)

      params = validate_parameters(params, definition['parameters'])
      targets = parse_targets('targets', targets)
      options = validate_options(options)

      ### Run the task ###
      task = TaskJob.new(name, params, options, targets)
      id = executor.add_job(task)

      { id: id }.to_json
    end

    def check_launch_fields(data, fields)
      return if fields.all? { |field| data.key?(field) }
      quoted = fields.map { |field| "'#{field}'" }
      raise Error.new(message: "You must provide values for #{quoted[0...-1].join(', ')}, and #{quoted.last}.")
    end

    def find_definition(label, name, definitions)
      raise Error.new(message: "#{label} #{name} not found.") unless definitions.key?(name)
      definitions[name]
    end

    def validate_parameters(parameters, known)
      raise Error.new(message: "The 'parameters' value should be a hash.") unless parameters.is_a?(Hash)
      extra = parameters.keys - known.keys
      raise Error.new(message: "Unknown parameters: #{extra}") unless extra.empty?

      # Normalize parameters, ensuring blank values are not passed
      parameters = normalize_values(parameters)
      logger.info("Normalized parameters: #{parameters.inspect}")

      # Check required parameters after normalization so blank values are caught
      missing = []
      known.each do |name, metadata|
        next if metadata['type']&.start_with?('Optional[')
        next if metadata.key?('default')
        missing << name unless parameters.key?(name)
      end
      raise Error.new(message: "Missing required parameters: #{missing}") unless missing.empty?
      parameters
    end

    def parse_targets(label, value)
      raise Error.new(message: "The '#{label}' value should be a string or an array.") unless value.is_a?(String) || value.is_a?(Array)
      if value.is_a?(Array)
        raise Error.new(message: "All target values must be strings.") unless value.all?(String)
        targets = value.map(&:strip).reject(&:empty?)
      else
        targets = value.split(',').map(&:strip).reject(&:empty?)
      end
      raise Error.new(message: "The '#{label}' value should not be empty.") if targets.empty?
      targets
    end

    def validate_options(options)
      raise Error.new(message: "The 'options' value should be a hash.") unless options.is_a?(Hash)
      unknown = options.keys - OPENBOLT_OPTIONS.keys
      raise Error.new(message: "Invalid options specified: #{unknown}") unless unknown.empty?

      # Normalize options, removing blank values
      options = normalize_values(options)
      logger.info("Normalized options: #{scrub(options, options.inspect)}")
      OPENBOLT_OPTIONS.each { |key, meta| options[key] ||= meta[:default] if meta.key?(:default) }
      logger.info("Options with required defaults: #{scrub(options, options.inspect)}")

      # Choria transport defaults: fill in config file, SSL certs, and
      # certname when the user has not provided them.
      if options['transport'] == 'choria'
        user_provided_config = options.key?('choria-config-file')

        unless user_provided_config
          shipped_config = File.join(File.dirname(__FILE__), 'config', 'choria-client.conf')
          if File.readable?(shipped_config)
            options['choria-config-file'] = shipped_config
          else
            logger.warn("Choria: shipped config at #{shipped_config} is not readable " \
                        "(exists=#{File.exist?(shipped_config)}). Check package installation " \
                        "and foreman-proxy user permissions.")
          end
        end

        if !user_provided_config
          missing_ssl = []
          missing_ssl << 'ssl_certificate' if Proxy::SETTINGS.ssl_certificate.to_s.strip.empty?
          missing_ssl << 'ssl_private_key' if Proxy::SETTINGS.ssl_private_key.to_s.strip.empty?
          missing_ssl << 'ssl_ca_file' if Proxy::SETTINGS.ssl_ca_file.to_s.strip.empty?

          if missing_ssl.empty?
            options['choria-ssl-cert'] ||= Proxy::SETTINGS.ssl_certificate
            options['choria-ssl-key']  ||= Proxy::SETTINGS.ssl_private_key
            options['choria-ssl-ca']   ||= Proxy::SETTINGS.ssl_ca_file
          else
            logger.warn("Choria: cannot default SSL from proxy settings, missing: #{missing_ssl.join(', ')}. " \
                        "Set choria-ssl-cert, choria-ssl-key, and choria-ssl-ca explicitly.")
          end
        elsif !options.key?('choria-ssl-cert')
          logger.info('Choria: custom config file provided without SSL options. ' \
                      'SSL settings will be read from the config file.')
        end

        unless options.key?('choria-mcollective-certname')
          cert_path = options['choria-ssl-cert']
          if cert_path.nil? && user_provided_config
            logger.info('Choria: custom config file provided, certname will come from the config file or ' \
                        "default to '<user>.mcollective'. Set 'choria-mcollective-certname' if needed.")
          elsif cert_path.nil?
            logger.warn('Choria: no choria-ssl-cert available, cannot derive mcollective-certname.')
          elsif !File.readable?(cert_path)
            logger.warn("Choria: cannot derive mcollective-certname, cert at #{cert_path} is not readable. " \
                        "Set 'choria-mcollective-certname' explicitly or fix file permissions.")
          else
            begin
              cert = OpenSSL::X509::Certificate.new(File.read(cert_path))
              cn = cert.subject.to_a.find { |name, _, _| name == 'CN' }
              if cn
                options['choria-mcollective-certname'] = cn[1]
              else
                logger.warn("Choria: certificate at #{cert_path} has no CN. " \
                            "Set 'choria-mcollective-certname' explicitly.")
              end
            rescue OpenSSL::X509::CertificateError => e
              raise Error.new(
                message: "Cannot read Choria certificate at #{cert_path}: #{e.message}. " \
                         "Set 'choria-mcollective-certname' explicitly or fix the certificate file."
              )
            end
          end
        end

        logger.info("Choria options after defaults: #{scrub(options, options.inspect)}")
      end

      # Validate option types
      options = options.to_h do |key, value|
        type = OPENBOLT_OPTIONS[key][:type]
        case type
        when :boolean
          if value.is_a?(String)
            value = value.downcase.strip
            raise Error.new(message: "Option #{key} must be a boolean 'true' or 'false'. Current value: #{value}") unless ['true', 'false'].include?(value)
            value = value == 'true'
          end
          raise Error.new(message: "Option #{key} must be a boolean true or false. It appears to be #{value.class}.") unless [TrueClass, FalseClass].include?(value.class)
        when :string
          raise Error.new(message: "Option #{key} must have a value when the option is specified.") if value.to_s.empty?
        when Array
          raise Error.new(message: "Option #{key} must have one of the following values: #{OPENBOLT_OPTIONS[key][:type]}") unless OPENBOLT_OPTIONS[key][:type].include?(value.to_s)
        end
        [key, value]
      end
      logger.info("Final options: #{scrub(options, options.inspect)}")
      options
    end

    # /job/:id/status
    def get_status(id)
      validate_job_id!(id)
      { status: executor.status(id) }.to_json
    end

    # /job/:id/result
    def get_result(id)
      validate_job_id!(id)
      result = executor.result(id)
      return result if result.is_a?(String)
      raise Error.new(message: "Job not found: #{id}") if result == :invalid
      result.to_json
    rescue Errno::ENOENT
      raise Error.new(message: "Result file not found for job: #{id}")
    end

    # DELETE /job/:id/artifacts
    def delete_artifacts(id)
      validate_job_id!(id)

      file_path = result_file_path(id)
      real_path = File.realpath(file_path)
      expected_dir = File.realpath(Plugin.settings.log_dir)
      raise Error.new(message: 'Invalid file path') unless real_path.start_with?(expected_dir)

      File.delete(file_path)
      executor.remove_job(id)
      logger.info("Deleted artifacts for job #{id}")
      { status: 'deleted', job_id: id }.to_json
    rescue Errno::ENOENT
      logger.warning("Artifacts not found for job #{id}")
      { status: 'not_found', job_id: id }.to_json
    end

    # Runs an openbolt command that is expected to produce JSON on stdout.
    # Returns the parsed JSON hash. Raises CliError on non-zero exit or
    # Error on JSON parse failure.
    def openbolt_json(command)
      stdout, stderr, exitcode = openbolt(command)
      unless exitcode.zero?
        raise CliError.new(
          message:  "Error running '#{command.first(4).join(' ')}'.",
          exitcode: exitcode,
          stdout:   stdout,
          stderr:   stderr,
          command:  command.join(' ')
        )
      end
      begin
        JSON.parse(stdout)
      rescue JSON::ParserError => e
        raise Error.new(
          message:   "Error parsing JSON output from '#{command.first(4).join(' ')}'.",
          exception: e
        )
      end
    end

    # Anything that needs to run an OpenBolt CLI command should use this.
    # At the moment, the full output is held in memory and passed back.
    # If this becomes a problem, we can stream to disk and point to it.
    #
    # For task runs, the log goes to stderr and the result to stdout when
    # --format json is specified. At some point, figure out how to make
    # OpenBolt's logger log to a file instead without having to have a special
    # project config file.
    # Returns [stdout, stderr, exitcode]. Handles the case where the
    # process is killed by a signal (exitstatus is nil).
    def openbolt(command)
      env = { 'BOLT_GEM' => 'true', 'BOLT_DISABLE_ANALYTICS' => 'true' }
      stdout, stderr, status = Open3.capture3(env, *command)
      exitcode = status.exitstatus
      if exitcode.nil?
        # 128 + signal follows the Unix/shell convention for signal exit codes.
        exitcode = 128 + (status.termsig || 0)
        stderr = "Process was killed by signal #{status.termsig}.\n#{stderr}"
      end
      [stdout, stderr, exitcode]
    end

    # Used only for display text that may contain sensitive OpenBolt
    # options values. Should not be used to pass anything to the CLI.
    def scrub(options, text)
      sensitive = options.select { |key, _| OPENBOLT_OPTIONS[key] && OPENBOLT_OPTIONS[key][:sensitive] }
      sensitive.each_value do |value|
        redact = value.to_s
        next if redact.empty?
        text = text.gsub(redact, '*****')
      end
      text
    end
  end
end
