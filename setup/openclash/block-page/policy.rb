require 'yaml'

module RoutePolicy
  DIRECT_NOTICE = 'DIRECT · AI blocked'
  HTTP_NOTICE = 'AI HTTP notice'
  NOTICE_RULE = 'ai-direct-notice'
  LOCAL_ZONES = %w[+.lan * +.10.in-addr.arpa +.168.192.in-addr.arpa +.127.in-addr.arpa].freeze
  LOCAL_RESOLVER = ['127.0.0.1:53#DIRECT'].freeze
  INCOMPLETE_REVISION = '0e9631339904f4a989c884781570b5756d82c9a3'
  SHARED_CHALLENGE = 'AND,((DOMAIN-SUFFIX,challenges.cloudflare.com),(DST-PORT,443))'

  def self.provider_updates(projection, services)
    source = projection.fetch('sources').fetch('local-rules')
    updates = {}
    %w[flow-music opencode].each do |id|
      name = services.fetch(id).fetch('providerKey')
      provider = projection.fetch('ruleProviders').fetch(name)
      raise 'Unexpected rule provider source' unless provider.fetch('source') == 'local-rules'
      urls = [INCOMPLETE_REVISION, source.fetch('revision')].map do |revision|
        [source.fetch('rawBaseUrl'), revision, provider.fetch('path')].join('/')
      end
      updates[name] = { 'from' => urls.first, 'to' => urls.last }
    end
    updates
  end

  def self.aggregate_provider(projection, directory)
    provider = projection.fetch('ruleProviders').fetch(projection.fetch('aiAllRuleset'))
    source_id = projection.fetch('sources').fetch(provider.fetch('source')).fetch('manifestSource')
    manifest = YAML.safe_load(File.read(File.join(directory, projection.fetch('upstreamSourceManifest'))))
    source = manifest.fetch('sources').fetch(source_id)
    {
      'url' => [source.fetch('rawBaseUrl'), source.fetch('revision'), provider.fetch('path')].join('/'),
      'group' => projection.fetch('iniMvp').fetch('aiOtherGroup')
    }
  end

  def self.catalog(root)
    directory = File.join(root, 'projections')
    projection = YAML.safe_load(File.read(File.join(directory, 'mihomo.yaml')))
    services = YAML.safe_load(File.read(File.join(root, 'catalogs/services.json')))
    core = YAML.safe_load(File.read(File.join(root, 'core/30-services.yaml')))
    profile = YAML.safe_load(File.read(File.join(root, 'profile.json')))
    dns = YAML.safe_load(File.read(File.join(root, 'dns.json')))
    raise 'Expected fake-IP exclusions' unless dns.fetch('fakeIpFilterMode') == 'blacklist'
    public_zones = dns.fetch('fakeIpFilter').reject { |zone| zone.end_with?('.lan') || zone.start_with?('localhost.') }
    by_id = services.fetch('services').to_h { |service| [service.fetch('id'), service] }
    groups = by_id.values.filter_map do |service|
      next if service.fetch('id') == 'flow-music'
      policy = service.key?('policy') ? services.fetch('policies').fetch(service['policy']) : service
      policy.fetch('group')
    end
    core.fetch('services').each do |name, service|
      next if name == 'flow-music'
      visible = service.dig('selector', 'visibleGroup')
      groups << visible if visible
    end
    # This overlay also accepts profiles that still route time servers to Claude.
    retired = ["GEOSITE,category-ntp,#{by_id.fetch('claude').fetch('group')}"]
    {
      'groups' => groups.uniq, 'direct' => profile.fetch('coreGroups').fetch('direct'), 'public_zones' => public_zones,
      'proxy_only' => [by_id.fetch('flow-music').fetch('group')], 'retired_rules' => retired,
      'provider_updates' => provider_updates(projection, by_id), 'aggregate' => aggregate_provider(projection, directory)
    }
  end

  def self.dhcp_domains
    response = IO.popen(['ubus', 'call', 'uci', 'get', '{"config":"dhcp","type":"domain"}'], &:read)
    raise 'Cannot read OpenWrt DNS records' unless $?.success?
    records = YAML.safe_load(response).fetch('values')
    records.values.flat_map do |record|
      next [] unless record['instance'].to_s.empty? && !record['ip'].to_s.empty?
      Array(record['name']).flat_map(&:split).map do |entry|
        name = entry.delete_suffix('.').downcase
        labels = name.split('.', -1)
        unless name.bytesize.between?(1, 253) && labels.all? { |label| label.match?(/\A[a-z0-9_-]{1,63}\z/) }
          raise 'Expected an exact OpenWrt DNS hostname'
        end
        name
      end
    end.uniq.sort
  end

  def self.local_dns(dns, resolver, public_zones)
    raise 'Expected fake-IP exclusions' unless dns.fetch('fake-ip-filter-mode', 'blacklist') == 'blacklist'
    domains = dhcp_domains
    dns['direct-nameserver'] = ["#{resolver}#DIRECT"]
    dns['direct-nameserver-follow-policy'] = false
    dns['fake-ip-filter'] = (LOCAL_ZONES.reverse + dns.fetch('fake-ip-filter', []) + public_zones + domains).uniq
    policy = dns['nameserver-policy'] ||= {}
    LOCAL_ZONES.each { |zone| policy[zone] = LOCAL_RESOLVER.dup }
    domains.each do |name|
      raise 'Conflicting local DNS policy' if policy.key?(name) && policy[name] != LOCAL_RESOLVER
      policy[name] = LOCAL_RESOLVER.dup
    end
    public_zones.each do |zone|
      raise 'Conflicting public DNS policy' if policy.key?(zone) && policy[zone] != dns['direct-nameserver']
      policy[zone] = dns['direct-nameserver'].dup
    end
  end

  def self.quic_guard(predicate)
    "AND,((NETWORK,UDP),(DST-PORT,443),(#{predicate})),REJECT"
  end

  def self.guard_rules(rules, groups, providers, aggregate)
    guarded = []
    consumed = nil
    rules.each_with_index do |rule, index|
      next if index == consumed
      guarded << rule
      kind, matcher, target, extra = rule.split(',', 4)
      next if extra || !groups.include?(target) || matcher == 'category-ntp'
      next unless %w[GEOSITE RULE-SET].include?(kind) && matcher.match?(/\A[A-Za-z0-9_!.-]+(?: [A-Za-z0-9_!.-]+)*\z/)
      predicate = "#{kind},#{matcher}"
      guard = quic_guard(predicate)
      if rules[index + 1] == guard
        consumed = index + 1
      elsif rules.include?(guard)
        raise 'Misplaced UDP guard'
      end
      provider = providers[matcher]
      if kind == 'RULE-SET' && target == aggregate.fetch('group') && provider &&
         provider['type'] == 'http' && provider['behavior'] == 'classical' && provider['url'] == aggregate.fetch('url')
        predicate = "AND,((#{predicate}),(NOT,((#{SHARED_CHALLENGE}))))"
        guarded[-1] = "#{predicate},#{target}"
        guard = quic_guard(predicate)
      end
      guarded << guard
    end
    guarded
  end

  def self.apply(config, settings)
    groups = settings.fetch('groups')
    local_dns(config.fetch('dns'), settings.fetch('resolver'), settings.fetch('public_zones'))
    settings.fetch('provider_updates').each do |name, update|
      provider = config.dig('rule-providers', name)
      next unless provider && provider['type'] == 'http' && provider['url'] == update.fetch('from')
      provider['url'] = update.fetch('to')
    end
    rules = config.fetch('rules') - settings.fetch('retired_rules')
    config['rules'] = guard_rules(rules, groups + settings.fetch('proxy_only'),
                                  config.fetch('rule-providers', {}), settings.fetch('aggregate'))
    replaced = false
    config.fetch('proxy-groups').each do |group|
      next unless groups.include?(group['name']) && group['type'] == 'select'
      group.fetch('proxies').map! do |choice|
        next choice unless [settings.fetch('direct'), 'DIRECT', DIRECT_NOTICE].include?(choice)
        replaced = true
        DIRECT_NOTICE
      end.uniq!
    end
    return config unless replaced

    notices = [
      { 'name' => DIRECT_NOTICE, 'type' => 'rematch', 'target-sub-rule' => NOTICE_RULE },
      { 'name' => HTTP_NOTICE, 'type' => 'http', 'server' => '127.0.0.1', 'port' => settings.fetch('notice_port') }
    ]
    proxies = config['proxies'] ||= []
    notices.each do |notice|
      existing = proxies.find { |proxy| proxy['name'] == notice['name'] }
      raise 'Notice proxy name conflict' if existing && existing != notice
      proxies << notice unless existing
    end
    sub_rules = config['sub-rules'] ||= {}
    rule = ["AND,((NETWORK,TCP),(DST-PORT,80)),#{HTTP_NOTICE}", 'MATCH,REJECT']
    raise 'Notice rule name conflict' if sub_rules.key?(NOTICE_RULE) && sub_rules[NOTICE_RULE] != rule
    sub_rules[NOTICE_RULE] = rule
    config
  end
end

if $PROGRAM_NAME == __FILE__
  case ARGV.fetch(0)
  when 'build'
    root = File.expand_path('../../../internal/config/ai-routing', __dir__)
    settings = RoutePolicy.catalog(root)
    dns_port = Integer(ARGV.fetch(1))
    notice_port = Integer(ARGV.fetch(2))
    abort 'Invalid listener ports' unless (1..65535).cover?(dns_port) && (1024..65535).cover?(notice_port) && dns_port != notice_port
    settings['resolver'] = "127.0.0.1:#{dns_port}"
    settings['notice_port'] = notice_port
    puts YAML.dump(settings)
  when 'apply'
    path = ARGV.fetch(1)
    settings = YAML.safe_load(File.read(ARGV.fetch(2)))
    config = YAML.safe_load(File.read(path), aliases: true)
    output = YAML.dump(RoutePolicy.apply(config, settings))
    temporary = "#{path}.notice.#{$$}"
    File.open(temporary, 'wx', 0600) { |file| file.write(output) }
    File.rename(temporary, path)
  else
    abort 'Usage: policy.rb build DNS_PORT NOTICE_PORT | apply PROFILE SETTINGS'
  end
end
