B = $(abspath ../..)
N ?= $(HOME)/Tools/ch4id/context
A = https://s3.WAW3-2.cloudferro.com/data-desk-archive/data-desk/$\
  attributions/data.parquet
S = /opt/homebrew/opt/sqlite/bin/sqlite3 -cmd '.load $B/ext/bric'
export W N
export BRIC_AUTO = 0
export BRIC_URL = http://127.0.0.1:9951/v1/messages
export BRIC_KEY = local
export BRIC_PASS = EXA_API_KEY
export BRIC_TIMEOUT = 1800
export BRIC_TURNS = 16
export BRIC_WARM = 1
export BRIC_PARAMS = {"max_tokens": 4096}
export BRIC_MODEL = $(shell jq -r '.model | split("/")[-2:] | join("/")' \
  ~/.config/tantalum/config.json)

run.db: job.sql brief.md skills
	$S $@ '.read job.sql'

skills: $B/skills
	rm -rf $@ && cp -R $< $@ && rm -r $@/aleph && sed -i '' \
	  '/attributions()/d' $@/archive/SKILL.md $@/archive/scripts/q

seed: run.db
	duckdb -bail -c '.read seed.sql'

warm: run.db
	$S run.db "select cell, bric_warm('claim', (select json_group_array(text) \
	  from (select text from doc where cell in ('', c.cell) \
	  order by cell, rowid))) from (select '' as cell union \
	  select cells ->> 1 from obs) c order by 1"

run: run.db
	$S run.db 'select bric_process(1)'

watch:
	watch -n 5 "$S -box run.db 'select state, count(*) from bric_status \
	  group by 1' 'select key, kind, turn, age, calls, cache_read, input, \
	  output from bric_attempt order by ts desc limit 20'"

eval:
	@duckdb -c "attach 'run.db' as r (type sqlite, read_only); \
	  select count(*) as n, count_if(111200 * sqrt((c.lat - a.lat) ^ 2 + \
	    ((c.lon - a.lon) * cos(radians(a.lat))) ^ 2) < 500) as site, \
	  count_if(c.kind = a.source_kind) as kind, \
	  count_if(lower(c.operator) is not distinct from lower(a.operator)) \
	    as operator, count_if(c.confidence = a.confidence) as confidence \
	  from r.claim c join '$A' a on a.id = c.key"

.PHONY: seed warm run watch eval
