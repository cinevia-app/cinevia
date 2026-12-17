#!/usr/bin/env ruby
# Zieht aus protokoll/openapi.yaml alle Beispiele und alle Aufzaehlungen fuer die Tests heraus:
#   ruby scripts/beispiele.rb                  # schreibt Tests/FilmhortProtokollTests/Beispiele.json
#
# Je Beispiel: Fundort, Schema (Name, "Liste<Name>" fuer { eintraege: [Name], weiter }) und Wert.
# Dazu je Schema die Aufzaehlungen (Pfad -> Werte) und die SHA-256 der Quelle, damit der Test merkt,
# wenn openapi.yaml geaendert und das Skript nicht neu gelaufen ist.
require 'yaml'
require 'json'
require 'date'
require 'digest'

wurzel = File.expand_path('..', __dir__)
quelle = File.expand_path('../protokoll/openapi.yaml', wurzel)
ziel = File.join(wurzel, 'Tests/FilmhortProtokollTests/Beispiele.json')
text = File.read(quelle)
d = YAML.safe_load(text, permitted_classes: [Date, Time], aliases: true)

def aufloesen(d, x)
  x.is_a?(Hash) && x['$ref'] ? d.dig(*x['$ref'].sub('#/', '').split('/')) : x
end

def schema_name(s)
  return nil unless s.is_a?(Hash)
  return s['$ref'].split('/').last if s['$ref']
  props = s['properties'] || {}
  if (props.keys - ['weiter']) == ['eintraege'] && props.dig('eintraege', 'items', '$ref')
    return "Liste<#{props['eintraege']['items']['$ref'].split('/').last}>"
  end
  raise "Inline-Schema ohne Namen: #{props.keys.join(',')}"
end

beispiele = []
d['paths'].each do |pfad, item|
  item.each do |methode, op|
    next unless op.is_a?(Hash) && op['operationId']
    teile = []
    teile << ['anfrage', op['requestBody']] if op['requestBody']
    (op['responses'] || {}).each { |st, r| teile << ["antwort #{st}", r] }
    teile.each do |wo, r|
      r = aufloesen(d, r)
      (r['content'] || {}).each do |medientyp, m|
        next unless medientyp.include?('json')
        typ = schema_name(m['schema'])
        liste = []
        liste << ['example', m['example']] if m.key?('example')
        (m['examples'] || {}).each { |k, v| liste << [k, aufloesen(d, v)['value']] }
        liste.each do |k, v|
          beispiele << { 'ort' => "#{methode.upcase} #{pfad} #{wo} #{k}", 'typ' => typ, 'wert' => v }
        end
      end
    end
  end
end
d['components']['schemas'].each do |name, s|
  beispiele << { 'ort' => "components/schemas/#{name}", 'typ' => name, 'wert' => s['example'] } if s.key?('example')
end

# Aufzaehlungen und Felder je Objekt: "Schema.feld.unterfeld" (Arrays mit [] im Pfad).
# allOf mit $ref uebernimmt die Felder des referenzierten Schemas.
aufz = {}
felder = {}
sammle = lambda do |s, pfad|
  return unless s.is_a?(Hash)
  aufz[pfad] = s['enum'] if s['enum']
  if s['properties']
    (felder[pfad] ||= []).concat(s['properties'].keys)
    s['properties'].each { |k, v| sammle.call(v, "#{pfad}.#{k}") }
  end
  sammle.call(s['items'], "#{pfad}[]") if s['items']
  (s['allOf'] || []).each do |t|
    if t['$ref']
      (felder[pfad] ||= []).concat(aufloesen(d, t)['properties'].keys)
    else
      sammle.call(t, pfad)
    end
  end
end
d['components']['schemas'].each { |name, s| sammle.call(s, name) }

fehlercodes = d.dig('components', 'schemas', 'Fehler', 'properties', 'code', 'examples')
grundcodes = d.dig('components', 'schemas', 'Grund', 'properties', 'code', 'examples')

aus = {
  'quelle_sha256' => Digest::SHA256.hexdigest(text),
  'schemas' => d['components']['schemas'].keys,
  'aufzaehlungen' => aufz,
  'felder' => felder.transform_values(&:sort),
  'fehlercodes' => fehlercodes,
  'grundcodes' => grundcodes,
  'beispiele' => beispiele,
}
File.write(ziel, JSON.pretty_generate(aus) + "\n")
puts "#{beispiele.size} Beispiele, #{aufz.size} Aufzaehlungen, #{felder.size} Objekte, #{aus['schemas'].size} Schemas -> #{ziel}"
