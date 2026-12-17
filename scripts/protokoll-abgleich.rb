#!/usr/bin/env ruby
# Protokoll-Abgleich (Server-Sitzung 25, Protokoll 1.0.0-rc.1): Einheitlichkeit von protokoll/openapi.yaml
# und MCP-Paritaet. Ruby, weil YAML dabei ist (keine Fremdbibliothek; wie FilmhortProtokoll/scripts/beispiele.rb).
#
#   ruby scripts/protokoll-abgleich.rb              # Exit 0 ohne Befund, sonst 1 mit Liste
#   ruby scripts/protokoll-abgleich.rb --schreiben  # dazu die Paritaetstabelle in protokoll/mcp.md neu schreiben
#
# Einheitlichkeit (Konventionen in openapi.yaml):
#   - jede Operation hat `x-recht` (keine, token, ein Recht oder die Sonderformen der Rechtematrix);
#     geschuetzte Operationen nennen 401, Operationen mit Recht 403;
#   - Listen mit `nach` antworten mit `weiter` und umgekehrt; Listen haben `eintraege`;
#   - `<feld>_werte` ist `MeldungsWerte` (Ausnahme: AuftragMeldung, dort schickt der Umwandler Objekte);
#   - `deprecated: true` nur fuer alte Namen aus FilmhortProtokoll/Veraltet.swift, und jeder alte Name steht da;
#   - `info.version` gleich `Protokoll.version` (Grundlagen.swift) und dem Beispiel in `GET /server`.
# MCP-Paritaet: jede Operation hat `x-mcp` (Werkzeuge oder Ressourcen) oder `x-mcp-ausnahme` (Begruendung);
# jedes Werkzeug und jede Ressource gibt es (Werkzeugdaten.Name, Ressourcen im Quelltext), und jedes Werkzeug
# hat ein REST-Gegenstueck. Die Tabelle in mcp.md (Abschnitt 2.1) wird daraus erzeugt.
require 'yaml'
require 'json'
require 'date'

WURZEL = File.expand_path('..', __dir__)
def lies(p)
  File.read(File.join(WURZEL, p))
end

d = YAML.safe_load(lies('protokoll/openapi.yaml'), permitted_classes: [Date, Time], aliases: true)
befunde = []
METHODEN = %w[get put post delete patch head].freeze
RECHTE = %w[lesen abspielen steuern pflegen umwandeln verwalten messen].freeze
SONDER = ['token', 'keine', 'token, eigenes oder verwalten', 'lesen, eigenes oder verwalten', 'token, nur das Geraet selbst'].freeze

def aufloesen(d, x)
  x.is_a?(Hash) && x['$ref'] ? d.dig(*x['$ref'].sub('#/', '').split('/')) : x
end

ops = []
d['paths'].each do |pfad, eintrag|
  eintrag.each do |m, op|
    next unless METHODEN.include?(m)
    ops << { pfad: pfad, methode: m.upcase, op: op, gemeinsam: eintrag['parameters'] || [] }
  end
end

# ---------------------------------------------------------------- Einheitlichkeit

ops.each do |o|
  name = "#{o[:methode]} #{o[:pfad]}"
  op = o[:op]
  recht = op['x-recht']
  codes = (op['responses'] || {}).keys.map(&:to_s)
  if recht.nil?
    befunde << "#{name}: ohne x-recht"
  elsif !(RECHTE.include?(recht) || SONDER.include?(recht))
    befunde << "#{name}: x-recht #{recht.inspect} unbekannt"
  else
    befunde << "#{name}: geschuetzt, aber ohne 401" if recht != 'keine' && !codes.include?('401')
    befunde << "#{name}: mit Recht, aber ohne 403" if !%w[keine token].include?(recht) && !codes.include?('403')
  end
  params = (o[:gemeinsam] + (op['parameters'] || [])).map { |p| aufloesen(d, p) }
  mit_nach = params.any? { |p| p['in'] == 'query' && p['name'] == 'nach' }
  r200 = aufloesen(d, (op['responses'] || {})['200'])
  schema = r200 && aufloesen(d, r200.dig('content', 'application/json', 'schema'))
  props = (schema && schema['properties']) || {}
  befunde << "#{name}: nach ohne weiter in der Antwort" if mit_nach && !props.key?('weiter')
  befunde << "#{name}: weiter ohne Parameter nach" if props.key?('weiter') && !mit_nach
  befunde << "#{name}: weiter ohne eintraege" if props.key?('weiter') && !props.key?('eintraege')
  # MCP
  mcp, ausnahme = op['x-mcp'], op['x-mcp-ausnahme']
  if mcp.nil? == ausnahme.nil?
    befunde << "#{name}: braucht genau eins von x-mcp und x-mcp-ausnahme"
  elsif ausnahme && ausnahme.strip.length < 20
    befunde << "#{name}: x-mcp-ausnahme ohne Begruendung"
  elsif mcp && (!mcp.is_a?(Array) || mcp.empty?)
    befunde << "#{name}: x-mcp muss eine nicht leere Liste sein"
  end
end

# *_werte und deprecated in allen Schemas (auch inline)
veraltet_swift = lies('FilmhortProtokoll/Sources/FilmhortProtokoll/Veraltet.swift')
alte_felder = veraltet_swift[/felder: \[String: String\] = \[(.*?)\]/m, 1].to_s.scan(/"([a-z_]+)": "([a-z_]+)"/).to_h
gefunden_veraltet = []
lauf = lambda do |x, ort|
  case x
  when Hash
    (x['properties'] || {}).each do |k, v|
      if k.end_with?('_werte') && !(v.is_a?(Hash) && v['$ref'] == '#/components/schemas/MeldungsWerte') && !ort.start_with?('AuftragMeldung')
        befunde << "#{ort}.#{k}: nicht MeldungsWerte"
      end
      if v.is_a?(Hash) && v['deprecated']
        gefunden_veraltet << k
        befunde << "#{ort}.#{k}: deprecated, aber nicht in Veraltet.felder" unless alte_felder.key?(k)
        befunde << "#{ort}.#{k}: alter Name ohne den neuen #{alte_felder[k]}" if alte_felder[k] && !x['properties'].key?(alte_felder[k])
      end
    end
    x.each { |k, v| lauf.call(v, k == 'properties' ? ort : "#{ort}") }
  when Array then x.each { |v| lauf.call(v, ort) }
  end
end
d['components']['schemas'].each { |n, s| lauf.call(s, n) }
ops.each { |o| lauf.call(o[:op], "#{o[:methode]} #{o[:pfad]}") }
(alte_felder.keys - gefunden_veraltet).each { |k| befunde << "Veraltet.felder #{k}: in openapi.yaml nicht als deprecated beschrieben" }

swift_version = lies('FilmhortProtokoll/Sources/FilmhortProtokoll/Grundlagen.swift')[/static let version = "([^"]+)"/, 1]
befunde << "info.version #{d['info']['version']} ungleich Protokoll.version #{swift_version}" if d['info']['version'] != swift_version
bsp = d.dig('paths', '/server', 'get', 'responses', '200', 'content', 'application/json', 'example') || {}
befunde << "Beispiel GET /server: protokoll_version #{bsp['protokoll_version']}" if bsp['protokoll_version'] != swift_version
befunde << "Beispiel GET /server: protokoll_versionen #{bsp['protokoll_versionen']}" unless (bsp['protokoll_versionen'] || []).include?(swift_version)

# ---------------------------------------------------------------- MCP-Paritaet

namen_swift = lies('FilmhortProtokoll/Sources/FilmhortProtokoll/Werkzeugdaten.swift')[/public enum Name \{(.*?)public static let alle/m, 1].to_s
werkzeuge = namen_swift.scan(/public static let \w+ = "([a-z_]+)"/).flatten
server_werkzeuge = JSON.parse(lies('Tests/FilmhortServerTests/Golden/mcp-tools-list.json')).map { |t| t['name'] }
ressourcen_beispiel = lies('FilmhortMCP/Sources/Beispielkatalog/Werkzeuge.swift').scan(%r{uri(?:Vorlage)?: "(mediathek://[^"\\]*)}).flatten
ressourcen_beispiel |= ['mediathek://dateien/{datei_id}/sidecar'] if lies('FilmhortMCP/Sources/Beispielkatalog/Werkzeuge.swift').include?('mediathek://dateien/')
ressourcen_server = lies('Sources/filmhort-server/MCP/MCPAnbindung.swift').scan(%r{uri(?:Vorlage)?: "(mediathek://[^"\\]*)}).flatten
alle_ressourcen = (ressourcen_beispiel | ressourcen_server)
benutzt = []
ops.each do |o|
  (o[:op]['x-mcp'] || []).each do |z|
    benutzt << z
    if z.include?('://')
      befunde << "#{o[:methode]} #{o[:pfad]}: Ressource #{z} gibt es nicht" unless alle_ressourcen.include?(z)
    else
      befunde << "#{o[:methode]} #{o[:pfad]}: Werkzeug #{z} gibt es nicht (Werkzeugdaten.Name)" unless werkzeuge.include?(z)
    end
  end
end
# Hilfe fuer den Betrieb (diagnose, bericht_erstellen; Auftrag 77) hat mit Absicht kein REST-Gegenstueck
nur_server = (lies('FilmhortProtokoll/Sources/FilmhortProtokoll/Werkzeugdaten.swift')[/public static let nurServer = \[([^\]]*)\]/, 1] || '')
  .split(',').map(&:strip).map { |n| namen_swift[/public static let #{n} = "([a-z_]+)"/, 1] }.compact
(werkzeuge - benutzt - nur_server).each { |w| befunde << "Werkzeug #{w}: kein REST-Gegenstueck in x-mcp" }
(server_werkzeuge - werkzeuge).each { |w| befunde << "Werkzeug #{w} im Server, nicht in Werkzeugdaten.Name" }

def wo(z, server_werkzeuge, ressourcen_server)
  im_server = z.include?('://') ? ressourcen_server.include?(z) : server_werkzeuge.include?(z)
  im_server ? "`#{z}`" : "`#{z}` (nur Beispielserver)"
end

zeilen = ops.map do |o|
  op = o[:op]
  gegen = if op['x-mcp']
            op['x-mcp'].map { |z| wo(z, server_werkzeuge, ressourcen_server) }.join(', ')
          else
            "Ausnahme: #{op['x-mcp-ausnahme']}"
          end
  "| `#{o[:methode]} #{o[:pfad]}` | #{op['x-recht']} | #{gegen} |"
end
mit_w = ops.count { |o| (o[:op]['x-mcp'] || []).any? { |z| !z.include?('://') } }
nur_r = ops.count { |o| (o[:op]['x-mcp'] || []).any? && o[:op]['x-mcp'].all? { |z| z.include?('://') } }
ausn = ops.count { |o| o[:op]['x-mcp-ausnahme'] }
luecken = ops.count { |o| o[:op]['x-mcp'].nil? && o[:op]['x-mcp-ausnahme'].nil? }
tabelle = <<~T
  <!-- paritaet:anfang (erzeugt: ruby scripts/protokoll-abgleich.rb --schreiben; Quelle x-mcp/x-mcp-ausnahme in openapi.yaml) -->
  #{ops.size} Operationen: #{mit_w} mit Werkzeug, #{nur_r} nur mit Ressource, #{ausn} begruendete Ausnahmen, #{luecken} Luecken.
  #{werkzeuge.size} Werkzeuge (#{server_werkzeuge.size} im Server), #{alle_ressourcen.size} Ressourcen und Vorlagen.

  | Operation | Recht | MCP-Gegenstueck oder Ausnahme |
  |---|---|---|
  #{zeilen.join("\n")}
  <!-- paritaet:ende -->
T

mcp_md = lies('protokoll/mcp.md')
alt = mcp_md[/<!-- paritaet:anfang.*?<!-- paritaet:ende -->\n/m]
if alt.nil?
  befunde << 'protokoll/mcp.md: Marken paritaet:anfang/ende fehlen'
elsif ARGV.include?('--schreiben')
  File.write(File.join(WURZEL, 'protokoll/mcp.md'), mcp_md.sub(alt) { tabelle })
elsif alt != tabelle
  befunde << 'protokoll/mcp.md: Paritaetstabelle veraltet (ruby scripts/protokoll-abgleich.rb --schreiben)'
end

puts "#{ops.size} Operationen, #{mit_w} mit Werkzeug, #{nur_r} nur Ressource, #{ausn} Ausnahmen, #{luecken} Luecken; " \
     "#{werkzeuge.size} Werkzeuge, #{alle_ressourcen.size} Ressourcen"
if befunde.empty?
  puts '0 Befunde'
  exit 0
end
befunde.each { |b| puts "- #{b}" }
puts "#{befunde.size} Befunde"
exit 1
