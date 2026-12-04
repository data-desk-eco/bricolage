.load ./ext/bric

-- the to-do table: a plume's key and the seed's record of it, which the
-- engine hands the agent as its first message
create table if not exists plume (key text primary key, data text);

create table if not exists plume_source (
  key            text primary key,
  source_label   text not null,
  source_kind    text not null check (
    source_kind in ('well', 'facility', 'pipeline', 'mine', 'landfill',
                    'natural', 'other')
  ),
  source_name    text,
  operator       text,
  attributed_ids text,
  lat            real,
  lon            real,
  confidence     text not null check (
    confidence in ('high', 'medium', 'low')
  ),
  paragraph      text not null,
  evidence       text,
  run_at         text default (datetime('now')),
  constraint "source_label is one to eight words"
    check (length(trim(source_label)) > 0
       and length(source_label) - length(replace(source_label, ' ', '')) < 8),
  constraint "every plume has a source position, the plume's own if no other"
    check (lat is not null and lon is not null),
  constraint "lat and lon are degrees"
    check (lat between -90 and 90 and lon between -180 and 180),
  constraint "attributed_ids is a json array of archive ids, or null"
    check (attributed_ids is null
        or (json_valid(attributed_ids) and json_type(attributed_ids) = 'array')),
  constraint "paragraph is 60 to 100 words: count them with wc -w and cut a sentence before inserting again"
    check (length(trim(paragraph)) - length(replace(trim(paragraph), ' ', ''))
           between 59 and 99),
  constraint "paragraph names no function: write for a reader, not the tools"
    check (paragraph not like '%()%'),
  constraint "paragraph is in the third person: no I or we"
    check (' ' || paragraph not glob '*[ (]I [a-z]*'
       and ' ' || lower(paragraph) not glob '*[ (]we [a-z]*'),
  constraint "evidence is a json array of urls, or null"
    check (evidence is null
        or (json_valid(evidence) and json_type(evidence) = 'array'))
);

create trigger if not exists plume_source_ids before insert on plume_source
  when new.attributed_ids is not null
   and exists (select 1
                 from json_each(new.attributed_ids)
                where substr(value, 1, instr(value, ':') - 1)
                      not in ('OGIM', 'OSM', 'GEM', 'MPS', 'GOGI', 'OVT', 'DD'))
begin
  select raise(abort,
    'every attributed id is an archive feature id, prefixed OGIM:, OSM:, GEM:, MPS:, GOGI:, OVT: or DD:');
end;

-- the archive is where a lead is found, not what it rests on: its tables
-- hold other publishers' records, and the evidence is those publishers' pages
create trigger if not exists plume_source_archive before insert on plume_source
  when exists (select 1 from json_each(new.evidence)
                where value like '%cloudferro.com/%')
begin
  select raise(abort,
    'evidence is never an archive url: cite the source behind the row');
end;

create trigger if not exists plume_source_confidence before insert on plume_source
  when new.confidence in ('high', 'medium')
   and (new.evidence is null or json_array_length(new.evidence) = 0)
   or new.confidence = 'high'
   and (new.attributed_ids is null or json_array_length(new.attributed_ids) = 0)
begin
  select raise(abort, 'high or medium confidence needs an evidence url, and
high a mapped feature in attributed_ids, or drop a level');
end;

-- a reader opens the evidence: a page, not an api call, a search or a
-- short link
create trigger if not exists plume_source_pages before insert on plume_source
  when exists (select 1 from json_each(new.evidence)
    where value glob '*[/.]api[./]*' or value like '%/api.php%'
       or value like '%nominatim.%' or value like '%/rest/services/%'
       or value like '%duckduckgo.%' or value like '%google.%/search%'
       or value like '%bing.com/search%' or value like '%goo.gl/%'
       or value like '%bit.ly/%' or value not like '%://%/_%')
begin
  select raise(abort,
    'evidence is a page a reader can open: no api calls, searches, short links
or bare home pages');
end;

-- a url is evidence only if this plume's session met it: in a tool's output,
-- a command other than the insert, or a search result. one written from
-- memory is refused, and so is an imagery request, which is a picture and
-- not a source
create trigger if not exists plume_source_evidence before insert on plume_source
  when exists (select 1 from json_each(new.evidence) e
    where e.value like '%/MapServer/export?%'
       or not exists (select 1 from bric_log l where l.key = new.key and (
      l.kind = 'receipt' and instr(l.text, e.value)
      or l.kind = 'call' and l.detail not like '{"command":"db %'
        and instr(l.detail, e.value))))
begin
  select raise(abort,
    'evidence holds only urls this session met, and never imagery');
end;

-- the sweep: a claim that names an operator is resolved to the register
-- entity behind it, so the published row carries an id and not only a
-- string. a name is resolved once: for the first claim of the run that gives
-- it, and never if it is in `known`, the names a run imports as resolved
-- already. the sweep was 15% of the cost of data desk's runs of 9 to 14
-- november 2026, and over half of its asks were for a name asked before
create table if not exists known (operator text primary key);

create table if not exists claim (
  key text primary key, operator text, source_name text, attributed_ids text
);

create trigger if not exists plume_source_claim after insert on plume_source
  when new.operator is not null
   and new.operator not in (select operator from claim)
   and new.operator not in (select operator from known)
begin
  insert or ignore into claim
  values (new.key, new.operator, new.source_name, new.attributed_ids);
end;

create table if not exists claim_operator (
  key           text primary key,
  operator_id   text,
  operator_name text,
  confidence    text not null check (confidence in ('high', 'medium', 'low')),
  paragraph     text not null check (paragraph not like '%()%'
                                    and length(paragraph) < 400),
  constraint "operator_id is lei:<20 chars>, gem:E<digits> or permid:<digits>"
    check (operator_id is null
        or operator_id glob 'lei:*' and length(operator_id) = 24
           and substr(operator_id, 5) not glob '*[^0-9A-Z]*'
        or operator_id glob 'gem:E[0-9]*'
           and substr(operator_id, 6) not glob '*[^0-9]*'
        or operator_id glob 'permid:[0-9]*'
           and substr(operator_id, 8) not glob '*[^0-9]*'),
  constraint "an id has its register name and no id has none"
    check ((operator_id is null) = (operator_name is null))
);

insert or replace into bric_job (source, target, brief, skills) values (
  'plume',
  'plume_source',
  'You are an expert methane emissions analyst. Identify the most likely
source of one methane plume. Your findings will be published and may be
used to hold the operator to account, so be careful, specific and honest
about uncertainty.

The message is the plume''s record. Its ID has a prefix that names the
provider: CM (Carbon Mapper), IMEO, SRON or DD (Data Desk). The record
gives the sensor, date, position, emission rate, a search radius for the
sensor, the day''s wind, the nearest mapped features with distance and
bearing, earlier detections nearby, and links to satellite pictures.
Start from the record. Use the archive skill to look further.

Method

1. Set the search area from the sensor''s accuracy:
   - TROPOMI (most IMEO and SRON plumes): the source is usually 2 to
     10 km from the position, often upwind.
   - GOES: several kilometres. VIIRS and Sentinel-3: about a kilometre.
   - Carbon Mapper aircraft: tens of metres. Tanager, EMIT, Sentinel-2,
     Landsat, EnMAP and PRISMA: up to a few hundred metres.
   The record''s search radius follows these figures. Do not move a
   precise position upwind: the wind explains the plume''s shape, not a
   different origin.
2. List the mapped infrastructure in that area. The record has the
   nearest features; query the archive if the area needs more.
3. Check the strongest candidates in satellite imagery. Unmapped
   equipment at a precise position beats a mapped facility kilometres
   away.
4. Check the plume''s history: repeated detections at one position mean a
   persistent source.
5. Identify the operator from regulator records, permits, operator
   websites, dated reports and anything else useful you find online.
   Search in the country''s own languages as well as English: most records
   for Russia, Central Asia, the Middle East, North Africa, Latin America
   and China are published only in Russian, Arabic, Spanish, Portuguese
   or Chinese. Read a page before you rely on it.

Earlier attributions in the archive are other models'' claims: use
them only as leads to check. Other plumes at the same site are being
attributed beside you: before you insert, read this run''s plume_source
rows within 2 km. Where they describe your site, use the same label,
kind, name and operator unless your evidence differs, and then say why.

Every plume gets an answer. When no equipment is identified, name the
area at the plume''s position, as in "Unmapped emitter, Dovletabad
field", at low confidence.

Output

- source_label: the source, in one to eight words, no more specific
  than the paragraph: name a shaft or a pad only if it is seen.
- source_kind: the type of equipment that emits the methane; natural for
  a geological seep or mud volcano, other when it is not known.
- source_name, operator: the facility and its operator, as sources name
  them. Fill operator only when a record names it for this site or
  its own feature; one inferred from the field, licence or a nearby
  site is not named here, only in the paragraph as likely.
- attributed_ids: the archive IDs of the assets responsible, the most
  specific first: the equipment or facility at the source, then the
  field, mine or licence it belongs to. Search the archive near the
  source for them. A field or mine point (GEM:M…) kilometres away
  belongs here when a record or the operator ties the plume to it. A
  feature only nearby, or one the paragraph rules out, does not. A page
  on the field, mine or company that does not place this site ties
  neither an operator nor a feature to it.
- lat, lon: the position of the source. Use the plume''s position only if
  the source is there.
- confidence: certainty that the methane comes from this site, ignoring
  the operator and the facility''s name.
  - high: the plume is on the site within the sensor''s accuracy, the
    equipment is seen, and no other candidate is that close.
  - medium: the most likely of a few candidates, with its equipment
    seen.
  - low: no equipment seen at the source, whatever the field or area
    around it, or a coarse position over several candidates.
  High or medium needs a URL in evidence.
- paragraph: 80 to 100 words for a reader who has not seen your work:
  the source, the evidence that places the emission there (including
  what the imagery shows) and what remains uncertain. Plain English,
  short sentences, in the third person. No tools, tables, IDs or
  account of your steps, and no figure or ranking a source does not
  give.
- evidence: the pages you read, as a reader would open them. An
  archive file, an api call or a search is not evidence: cite the
  provider''s page or the record the row came from.

An honest low-confidence answer is better than a confident guess.',
  './skills/{archive,imagery,carbon-mapper,web}'
);

insert or replace into bric_job (source, target, brief, skills) values (
  'claim',
  'claim_operator',
  'You are an expert methane emissions analyst. A colleague has attributed
a plume to a source and named its operator. Match that operator to the
legal entity a company register holds for it. The message gives the
operator, the source name and the site''s feature IDs. Read the archive
skill first.

Method

1. If the features include a GEM asset, find its owners in GEM''s
   ownership records. GEM''s company register gives each owner''s LEI and
   PermID.
2. Otherwise, search GEM''s company register and GLEIF by name. Try the
   name in its original language and script as well as in English, and
   trading and former names.
3. Choose the entity that operates the site, not its ultimate parent.
   If the operator is a subsidiary that no register holds, leave the ID
   empty. Do not substitute the parent.

Take every ID from a register record you have read, never from an
earlier attribution.

Output

- operator_id: the entity''s LEI as lei:<LEI> if it has one, otherwise
  its GEM ID as gem:<ID>, otherwise its PermID as permid:<ID>. Leave it
  empty if no register holds the entity.
- operator_name: the entity''s name exactly as the register spells it.
  Leave it empty when operator_id is empty.
- confidence: how certain you are that this entity operates the source.
  - high: an ownership record for the site''s own feature names it.
  - medium: the names match and the location fits, without an
    ownership record.
  - low: only the name matches, or several entities fit.
- paragraph: one or two plain sentences on why this entity is the
  operator, or why no register holds it. Do not mention tools or tables.',
  './skills/archive'
);
