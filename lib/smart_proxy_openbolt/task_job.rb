require 'smart_proxy_openbolt/error'
require 'smart_proxy_openbolt/job'

module Proxy::OpenBolt
  class TaskJob < Job
    attr_reader :targets

    # NOTE: Validation of all objects initialized here should be done in
    # main.rb BEFORE creating this object.
    def initialize(name, parameters, options, targets)
      super(name, parameters, options)
      @targets = targets
    end

    def execute
      run_openbolt(['task', 'run', @name, '--targets', @targets.join(',')])
    end
  end
end
