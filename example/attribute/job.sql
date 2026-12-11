create table if not exists obs (
  key text primary key, cells text, data text, close blob, wide blob);
create table if not exists doc (
  cell text, name text, text text, primary key (cell, name));
create table if not exists claim (
  key        text primary key,
  label      text not null,
  kind       text not null check (kind in ('well', 'facility', 'pipeline',
               'mine', 'landfill', 'natural', 'other')),
  name       text,
  operator   text,
  source     text,
  quote      text,
  ids        text,
  lat        real not null check (lat between -90 and 90),
  lon        real not null check (lon between -180 and 180),
  confidence text not null check (confidence in ('high', 'medium', 'low')),
  paragraph  text not null,
  constraint "label is one to eight words"
    check (length(trim(label)) > 0
       and length(label) - length(replace(label, ' ', '')) < 8),
  constraint "ids is a json array of archive ids, or null"
    check (ids is null or json_valid(ids) and json_type(ids) = 'array'),
  constraint "high confidence needs a mapped feature in ids, or drop a level"
    check (confidence <> 'high' or json_array_length(ids) > 0),
  constraint "source and quote go together"
    check ((source is null) = (quote is null)),
  constraint "paragraph is 40 to 100 words: count them with wc -w"
    check (length(trim(paragraph)) - length(replace(trim(paragraph), ' ', ''))
           between 39 and 99)
);

create trigger if not exists claim_operator before insert on claim
  when new.operator is not null and new.source is null
   and not exists (select 1 from obs
                    where key = new.key and instr(data, new.operator))
begin
  select raise(abort, 'an operator that the record does not name needs a
source, the url of a page you read, and a quote from that page that names it');
end;

create trigger if not exists claim_cites before insert on claim
  when new.source is not null
begin
  select cites(new.source, new.quote);
end;

create trigger if not exists claim_doc after insert on claim
begin
  insert or replace into doc
  select cells ->> '$[#-1]', new.key,
    format('%s at %.4f, %.4f: %s (%s)%s%s. Confidence %s. %s%s', new.key,
      new.lat, new.lon, new.label, new.kind, ', ' || new.name,
      ', operator ' || new.operator, new.confidence, new.paragraph,
      ' Source: ' || new.source || ' "' || new.quote || '"')
  from obs where key = new.key;
end;

insert or replace into bric_job (source, target, brief, skills, context)
values ('obs', 'claim', readfile('brief.md') || '
The skills follow, so you need not read them with cat.

' || readfile('skills/archive/SKILL.md') || readfile('skills/imagery/SKILL.md')
  || readfile('skills/carbon-mapper/SKILL.md')
  || readfile('skills/web/SKILL.md'),
  './skills/{archive,imagery,carbon-mapper,web}',
  'select json_group_array(text) from (select d.text
     from obs o, json_each(o.cells) c join doc d on d.cell = c.value
    where o.key = ?1 order by c.key, d.rowid)');
