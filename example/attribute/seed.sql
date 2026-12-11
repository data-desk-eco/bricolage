set threads = 1;
install httpfs; load httpfs; install sqlite; load sqlite;
install spatial; load spatial;
install h3 from community; load h3;
create or replace secret (type s3, key_id '', secret '', region 'WAW3-2',
  endpoint 's3.WAW3-2.cloudferro.com', url_style 'path');
attach 'run.db' as r (type sqlite);
create macro b(p) as 's3://data-desk-archive/' || p;
create macro h(lat, lon, n) as h3_latlng_to_cell_string(lat, lon, n);
create macro m(a, b, c, d) as
  (111200 * sqrt((a - c) ^ 2 + ((b - d) * cos(radians(a))) ^ 2))::int;

create temp table seen as
select id, kind, satellite as sensor, date::varchar as date, lat, lon,
  rate_kg_h
from read_parquet([b(p || '/detections/data.parquet')
  for p in ['carbon-mapper', 'imeo', 'sron', 'data-desk']],
  union_by_name = true)
where kind = 'plume' and valid
union all
select 'EOG:' || id, 'flare', 'VIIRS', first_seen || ' to ' || last_seen,
  lat, lon, null
from read_parquet(b('eog/flares/data.parquet'));

create temp table o as
select s.*, coalesce(lower(c.iso3), '-') as iso
from query('from seen where ' || getenv('W')) s
left join read_parquet(b('natural-earth/source/countries.parquet')) c
  on st_contains(c.geometry, st_point(s.lon, s.lat))
where id not in (select key from r.obs);

create macro frame(lat, lon, km, px) as format(
  'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/'
  || 'MapServer/export?f=image&format=jpg&bboxSR=4326&imageSR=4326&size='
  || '{},{}&bbox={:.5f},{:.5f},{:.5f},{:.5f}', px, px,
  lon - km / 222.4 / cos(radians(lat)), lat - km / 222.4,
  lon + km / 222.4 / cos(radians(lat)), lat + km / 222.4);
set variable u = (select list(frame(lat, lon, 1, 896))
  || list(frame(lat, lon, 5, 640)) from o);
create temp table pic as
select filename as u, content from read_blob(getvariable('u'))
where content[:2] = '\xFF\xD8'::blob;

create temp table fac as
select id, kind, name, operator, operator_source as operator_from, lat, lon,
  round(hectares, 1) as ha
from read_parquet(b('data-desk/facilities/data.parquet'))
where h(lat, lon, 5) in (select h(lat, lon, 5) from o);

create temp table det as
from read_parquet(b('data-desk/source/facility_detections.parquet'))
where facility_id in (select id from fac);

set variable g = (
  select list(file) || [b('gem/infrastructure/data.parquet')]
  from glob(b('*/infrastructure/cell=*/data.parquet'))
  where regexp_extract(file, 'cell=(\w+)', 1)
    in (select h(lat, lon, 1) from o));
create temp table feat as
select o.id as oid, f.id, f.kind, f.name, f.operator,
  m(o.lat, o.lon, f.lat, f.lon) as m, (select list(owner_name || ' '
      || share_pct || '%') from read_parquet(b('gem/source/ownership.parquet'))
    where subject_kind = 'asset' and 'GEM:' || subject_id = f.id) as owners
from read_parquet(getvariable('g'), union_by_name = true) f
join o on f.lat between o.lat - .03 and o.lat + .03
  and f.lon between o.lon - .03 / cos(radians(o.lat))
    and o.lon + .03 / cos(radians(o.lat))
qualify row_number() over (partition by o.id order by m) <= 12;

insert into r.obs
select o.id, ['', o.iso, h(o.lat, o.lon, 5), h(o.lat, o.lon, 7)]::json,
  json_object('kind', o.kind, 'sensor', o.sensor, 'date', o.date,
    'lat', o.lat, 'lon', o.lon, 'rate_kg_h', o.rate_kg_h,
    'facility', (select {id: f.id, kind: f.kind, name: f.name,
        operator: f.operator, operator_from: f.operator_from, rule: d.rule,
        metres: d.metres}
      from det d join fac f on f.id = d.facility_id where d.id = o.id),
    'plumes_within_500m', (select count(*) from seen s
      where s.kind = 'plume' and s.id <> o.id
        and m(o.lat, o.lon, s.lat, s.lon) < 500),
    'features', (select list({id: id, kind: kind, name: name,
        operator: operator, owners: owners, m: m} order by m)
      from feat where oid = o.id)),
  (select content from pic where u = frame(o.lat, o.lon, 1, 896)),
  (select content from pic where u = frame(o.lat, o.lon, 5, 640))
from o order by 2;

insert or ignore into r.doc
select lower(regexp_extract(filename, 'regions/[^/]+/(\w+)/', 1)),
  parse_filename(filename), content
from read_text([getenv('N') || '/sensors.md',
  getenv('N') || '/regions/*/*/*.md']) order by filename;

insert or ignore into r.doc
select '', 'cases', 'Worked cases' || chr(10) || string_agg(concat(chr(10), id,
  ' at ', round(lat, 4), ', ', round(lon, 4), ': ', source_label, ' (',
  source_kind, ')', ', operator ' || operator, '. Confidence ', confidence,
  '. ', paragraph), chr(10) order by source_kind, id)
from (from read_parquet(b('data-desk/attributions/data.parquet'))
  where verified = 'confirmed' and id not in (select id from o)
  qualify row_number() over (partition by source_kind order by hash(id)) <= 5);

insert or ignore into r.doc
select h(lat, lon, 5), 'facilities',
  'Mapped facilities in this area: id | kind | name | operator (where the '
  || 'name of the operator comes from) | lat, lon | hectares | plumes and '
  || 'flares that a position rule gives it' || chr(10)
  || string_agg(concat_ws(' | ', id, kind, coalesce(name, ''),
    coalesce(operator || ' (' || operator_from || ')', ''),
    lat || ', ' || lon, ha, n),
    chr(10) order by n desc, id)
from (select f.*, round(f.lat, 4) as lat, round(f.lon, 4) as lon,
    (select count(*) from det where facility_id = f.id) as n from fac f
  qualify row_number() over (partition by h(f.lat, f.lon, 5)
    order by n desc, id) <= 150)
group by 1;

insert or ignore into r.doc
select h(lat, lon, 7), id,
  concat(id, ' at ', round(lat, 4), ', ', round(lon, 4), ': ', source_label,
    ' (', source_kind, ')', ', ' || source_name, ', operator ' || operator,
    '. Confidence ', confidence, ', review ', verified, '. ', paragraph,
    ' Evidence: ' || array_to_string(evidence, ' '))
from read_parquet(b('data-desk/attributions/data.parquet'))
where verified in ('confirmed', 'grandfathered')
  and id not in (select id from o)
  and h(lat, lon, 7) in (select h(lat, lon, 7) from o)
qualify row_number() over (partition by h(lat, lon, 7)
  order by verified, id) <= 20;
