#!/usr/bin/env ruby
# Protocol reconciliation (server session 25, protocol 1.0.0-rc.1): consistency of protocol/openapi.yaml
# and MCP parity. Ruby, because YAML is built in (no third-party library; like CineviaProtocol/scripts/examples.rb).
#
#   ruby scripts/protocol-reconciliation.rb          # exit 0 without findings, otherwise 1 with a list
#   ruby scripts/protocol-reconciliation.rb --write  # also rewrite the parity table in protocol/mcp.md
#
# Consistency (conventions in openapi.yaml):
#   - every operation has `x-permission` (none, token, a permission or the special forms of the permission matrix);
#     protected operations name 401, operations with a permission 403;
#   - lists with `after` respond with `next` and vice versa; lists have `items`;
#   - `<field>_values` is `MessageValues` (exception: JobMessage, where the converter sends objects);
#   - `deprecated: true` only for old names from CineviaProtocol/Stale.swift, and every old name is there;
#   - the major version of `info.version` matches the path (`WireProtocol.path`, Basics.swift), and the example of
#     `GET /server` names `WireProtocol.version`.
# MCP parity: every operation has `x-mcp` (tools or resources) or `x-mcp-exception` (justification);
# every tool and every resource exists (ToolData.Name, resources in the source code), and every tool
# has a REST counterpart. The table in mcp.md (section 2.1) is generated from it.
require 'yaml'
require 'json'
require 'date'

ROOT = File.expand_path('..', __dir__)
def read(p)
  File.read(File.join(ROOT, p))
end

d = YAML.safe_load(read('protocol/openapi.yaml'), permitted_classes: [Date, Time], aliases: true)
findings = []
METHODS = %w[get put post delete patch head].freeze
PERMISSIONS = %w[read play control maintain convert manage measure].freeze
SPECIAL = ['token', 'none', 'token, own or manage', 'read, own or manage', 'token, only the device itself', 'invite or manage'].freeze

def resolve(d, x)
  x.is_a?(Hash) && x['$ref'] ? d.dig(*x['$ref'].sub('#/', '').split('/')) : x
end

ops = []
d['paths'].each do |path, item|
  item.each do |m, op|
    next unless METHODS.include?(m)
    ops << { path: path, method: m.upcase, op: op, shared: item['parameters'] || [] }
  end
end

# ---------------------------------------------------------------- Consistency

ops.each do |o|
  name = "#{o[:method]} #{o[:path]}"
  op = o[:op]
  permission = op['x-permission']
  codes = (op['responses'] || {}).keys.map(&:to_s)
  if permission.nil?
    findings << "#{name}: without x-permission"
  elsif !(PERMISSIONS.include?(permission) || SPECIAL.include?(permission))
    findings << "#{name}: x-permission #{permission.inspect} unknown"
  else
    findings << "#{name}: protected, but without 401" if permission != 'none' && !codes.include?('401')
    findings << "#{name}: with a permission, but without 403" if !%w[none token].include?(permission) && !codes.include?('403')
  end
  params = (o[:shared] + (op['parameters'] || [])).map { |p| resolve(d, p) }
  with_after = params.any? { |p| p['in'] == 'query' && p['name'] == 'after' }
  r200 = resolve(d, (op['responses'] || {})['200'])
  schema = r200 && resolve(d, r200.dig('content', 'application/json', 'schema'))
  props = (schema && schema['properties']) || {}
  findings << "#{name}: after without next in the response" if with_after && !props.key?('next')
  findings << "#{name}: next without parameter after" if props.key?('next') && !with_after
  findings << "#{name}: next without items" if props.key?('next') && !props.key?('items')
  # MCP
  mcp, exception = op['x-mcp'], op['x-mcp-exception']
  if mcp.nil? == exception.nil?
    findings << "#{name}: needs exactly one of x-mcp and x-mcp-exception"
  elsif exception && exception.strip.length < 20
    findings << "#{name}: x-mcp-exception without justification"
  elsif mcp && (!mcp.is_a?(Array) || mcp.empty?)
    findings << "#{name}: x-mcp must be a non-empty list"
  end
end

# *_values and deprecated in all schemas (inline too)
stale_swift = read('CineviaProtocol/Sources/CineviaProtocol/Stale.swift')
old_fields = stale_swift[/fields: \[String: String\] = \[(.*?)\]/m, 1].to_s.scan(/"([a-z_]+)": "([a-z_]+)"/).to_h
found_deprecated = []
walk = lambda do |x, place|
  case x
  when Hash
    (x['properties'] || {}).each do |k, v|
      if k.end_with?('_values') && !(v.is_a?(Hash) && v['$ref'] == '#/components/schemas/MessageValues') && !place.start_with?('JobMessage')
        findings << "#{place}.#{k}: not MessageValues"
      end
      if v.is_a?(Hash) && v['deprecated']
        found_deprecated << k
        findings << "#{place}.#{k}: deprecated, but not in Stale.fields" unless old_fields.key?(k)
        findings << "#{place}.#{k}: old name without the new #{old_fields[k]}" if old_fields[k] && !x['properties'].key?(old_fields[k])
      end
    end
    x.each { |_, v| walk.call(v, place) }
  when Array then x.each { |v| walk.call(v, place) }
  end
end
d['components']['schemas'].each { |n, s| walk.call(s, n) }
ops.each { |o| walk.call(o[:op], "#{o[:method]} #{o[:path]}") }
(old_fields.keys - found_deprecated).each { |k| findings << "Stale.fields #{k}: not described as deprecated in openapi.yaml" }

basics = read('CineviaProtocol/Sources/CineviaProtocol/Basics.swift')
swift_version = basics[/static let version = "([^"]+)"/, 1]
swift_major = basics[%r{static let path = "/api/v(\d+)"}, 1]
info_major = d['info']['version'].to_s[/\A(\d+)\./, 1]
findings << "info.version #{d['info']['version']}: major version not #{swift_major} of WireProtocol.path" if info_major != swift_major
example = d.dig('paths', '/server', 'get', 'responses', '200', 'content', 'application/json', 'example') || {}
findings << "Example GET /server: protocol_version #{example['protocol_version']}" if example['protocol_version'] != swift_version
findings << "Example GET /server: protocol_versions #{example['protocol_versions']}" unless (example['protocol_versions'] || []).include?(swift_version)

# ---------------------------------------------------------------- MCP parity

names_swift = read('CineviaProtocol/Sources/CineviaProtocol/ToolData.swift')[/public enum Name \{(.*?)public static let all/m, 1].to_s
tools = names_swift.scan(/public static let \w+ = "([a-z_]+)"/).flatten
server_tools = JSON.parse(read('Tests/CineviaServerTests/Golden/mcp-tools-list.json')).map { |t| t['name'] }
example_tools_swift = read('CineviaMCP/Sources/ExampleCatalog/Tools.swift')
example_resources = example_tools_swift.scan(%r{uri(?:Template)?: "(cinevia://[^"\\]*)}).flatten
example_resources |= ['cinevia://files/{file_id}/sidecar'] if example_tools_swift.include?('cinevia://files/')
server_resources = read('Sources/cinevia-server/MCP/MCPIntegration.swift').scan(%r{uri(?:Template)?: "(cinevia://[^"\\]*)}).flatten
all_resources = (example_resources | server_resources)
used = []
ops.each do |o|
  (o[:op]['x-mcp'] || []).each do |z|
    used << z
    if z.include?('://')
      findings << "#{o[:method]} #{o[:path]}: resource #{z} does not exist" unless all_resources.include?(z)
    else
      findings << "#{o[:method]} #{o[:path]}: tool #{z} does not exist (ToolData.Name)" unless tools.include?(z)
    end
  end
end
# Help for operations (diagnosis, create_report; task 77) has no REST counterpart on purpose
only_server = (read('CineviaProtocol/Sources/CineviaProtocol/ToolData.swift')[/public static let onlyServer = \[([^\]]*)\]/, 1] || '')
  .split(',').map(&:strip).map { |n| names_swift[/public static let #{n} = "([a-z_]+)"/, 1] }.compact
(tools - used - only_server).each { |w| findings << "Tool #{w}: no REST counterpart in x-mcp" }
(server_tools - tools).each { |w| findings << "Tool #{w} in the server, not in ToolData.Name" }

def where(z, server_tools, server_resources)
  on_server = z.include?('://') ? server_resources.include?(z) : server_tools.include?(z)
  on_server ? "`#{z}`" : "`#{z}` (example server only)"
end

rows = ops.map do |o|
  op = o[:op]
  counterpart = if op['x-mcp']
                  op['x-mcp'].map { |z| where(z, server_tools, server_resources) }.join(', ')
                else
                  "Exception: #{op['x-mcp-exception']}"
                end
  "| `#{o[:method]} #{o[:path]}` | #{op['x-permission']} | #{counterpart} |"
end
with_tool = ops.count { |o| (o[:op]['x-mcp'] || []).any? { |z| !z.include?('://') } }
resource_only = ops.count { |o| (o[:op]['x-mcp'] || []).any? && o[:op]['x-mcp'].all? { |z| z.include?('://') } }
exceptions = ops.count { |o| o[:op]['x-mcp-exception'] }
gaps = ops.count { |o| o[:op]['x-mcp'].nil? && o[:op]['x-mcp-exception'].nil? }
table = <<~T
  <!-- parity:start (generated: ruby scripts/protocol-reconciliation.rb --write; source x-mcp/x-mcp-exception in openapi.yaml) -->
  #{ops.size} operations: #{with_tool} with a tool, #{resource_only} with a resource only, #{exceptions} justified exceptions, #{gaps} gaps.
  #{tools.size} tools (#{server_tools.size} on the server), #{all_resources.size} resources and templates.

  | Operation | Permission | MCP counterpart or exception |
  |---|---|---|
  #{rows.join("\n")}
  <!-- parity:end -->
T

mcp_md = read('protocol/mcp.md')
old = mcp_md[/<!-- parity:start.*?<!-- parity:end -->\n/m]
if old.nil?
  findings << 'protocol/mcp.md: markers parity:start/end missing'
elsif ARGV.include?('--write')
  File.write(File.join(ROOT, 'protocol/mcp.md'), mcp_md.sub(old) { table })
elsif old != table
  findings << 'protocol/mcp.md: parity table out of date (ruby scripts/protocol-reconciliation.rb --write)'
end

puts "#{ops.size} operations, #{with_tool} with a tool, #{resource_only} resource only, #{exceptions} exceptions, #{gaps} gaps; " \
     "#{tools.size} tools, #{all_resources.size} resources"
if findings.empty?
  puts '0 findings'
  exit 0
end
findings.each { |b| puts "- #{b}" }
puts "#{findings.size} findings"
exit 1
