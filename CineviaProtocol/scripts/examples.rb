#!/usr/bin/env ruby
# Extracts all examples and all enums from protocol/openapi.yaml for the tests:
#   ruby scripts/examples.rb                   # writes Tests/CineviaProtocolTests/Examples.json
#
# Per example: location, schema (name, "List<Name>" for { items: [Name], next }) and value.
# Plus per schema the enums (path -> values) and the SHA-256 of the source, so the test notices
# when openapi.yaml was changed and the script was not run again.
require 'yaml'
require 'json'
require 'date'
require 'digest'

root = File.expand_path('..', __dir__)
source = File.expand_path('../protocol/openapi.yaml', root)
target = File.join(root, 'Tests/CineviaProtocolTests/Examples.json')
text = File.read(source)
d = YAML.safe_load(text, permitted_classes: [Date, Time], aliases: true)

def resolve(d, x)
  x.is_a?(Hash) && x['$ref'] ? d.dig(*x['$ref'].sub('#/', '').split('/')) : x
end

def schema_name(s)
  return nil unless s.is_a?(Hash)
  return s['$ref'].split('/').last if s['$ref']
  props = s['properties'] || {}
  if (props.keys - ['next']) == ['items'] && props.dig('items', 'items', '$ref')
    return "List<#{props['items']['items']['$ref'].split('/').last}>"
  end
  raise "Inline schema without a name: #{props.keys.join(',')}"
end

examples = []
d['paths'].each do |path, item|
  item.each do |method, op|
    next unless op.is_a?(Hash) && op['operationId']
    parts = []
    parts << ['request', op['requestBody']] if op['requestBody']
    (op['responses'] || {}).each { |st, r| parts << ["response #{st}", r] }
    parts.each do |where, r|
      r = resolve(d, r)
      (r['content'] || {}).each do |media_type, m|
        next unless media_type.include?('json')
        type = schema_name(m['schema'])
        list = []
        list << ['example', m['example']] if m.key?('example')
        (m['examples'] || {}).each { |k, v| list << [k, resolve(d, v)['value']] }
        list.each do |k, v|
          examples << { 'place' => "#{method.upcase} #{path} #{where} #{k}", 'type' => type, 'value' => v }
        end
      end
    end
  end
end
d['components']['schemas'].each do |name, s|
  examples << { 'place' => "components/schemas/#{name}", 'type' => name, 'value' => s['example'] } if s.key?('example')
end

# Enums and fields per object: "Schema.field.subfield" (arrays with [] in the path).
# allOf with $ref takes over the fields of the referenced schema.
enums = {}
fields = {}
collect = lambda do |s, path|
  return unless s.is_a?(Hash)
  enums[path] = s['enum'] if s['enum']
  if s['properties']
    (fields[path] ||= []).concat(s['properties'].keys)
    s['properties'].each { |k, v| collect.call(v, "#{path}.#{k}") }
  end
  collect.call(s['items'], "#{path}[]") if s['items']
  (s['allOf'] || []).each do |t|
    if t['$ref']
      (fields[path] ||= []).concat(resolve(d, t)['properties'].keys)
    else
      collect.call(t, path)
    end
  end
end
d['components']['schemas'].each { |name, s| collect.call(s, name) }

error_codes = d.dig('components', 'schemas', 'Problem', 'properties', 'code', 'examples')
reason_codes = d.dig('components', 'schemas', 'Reason', 'properties', 'code', 'examples')

out = {
  'source_sha256' => Digest::SHA256.hexdigest(text),
  'schemas' => d['components']['schemas'].keys,
  'enums' => enums,
  'fields' => fields.transform_values(&:sort),
  'errorCodes' => error_codes,
  'reasonCodes' => reason_codes,
  'examples' => examples,
}
File.write(target, JSON.pretty_generate(out) + "\n")
puts "#{examples.size} examples, #{enums.size} enums, #{fields.size} objects, #{out['schemas'].size} schemas -> #{target}"
