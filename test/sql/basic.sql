-- pg_promise_guard: the tests break the promises for real and then check that
-- the extension says so. Two things are asserted on purpose:
--
--   1. that the guarantee IS actually gone (the duplicate goes in, the audit
--      row is missing). Without this the suite would prove that the extension
--      reads the catalog, not that the catalog fact means what we claim.
--   2. that a healthy schema reports NOTHING. A checker that always finds
--      something gets ignored, and then it is not a checker.
--
-- SHOW_CONTEXT never: the CONTEXT line carries source positions that shift with
-- every edit of the SQL, and the test would break on cosmetic changes.
\set SHOW_CONTEXT never

-- No CASCADE: since 0.2.10 pg_living_assertions is optional. Only watch() relies on it
-- (reading the catalog is this extension's job, REMEMBERING that it was read is not), and
-- everything up to the watch() section below runs without it.
CREATE EXTENSION pg_promise_guard;
SELECT count(*) AS living_assertions_installed
  FROM pg_extension WHERE extname = 'pg_living_assertions';

-- The extension installs into its own schema (see the .control), so without
-- this every call below resolves to nothing and the suite would pass while
-- testing none of the detection.
SET search_path = promise_guard, public;

CREATE SCHEMA pgd;

-- ===========================================================================
-- A clean schema must be silent.
-- ===========================================================================
CREATE TABLE pgd.ok (id int PRIMARY KEY, v text NOT NULL);
CREATE UNIQUE INDEX ok_v ON pgd.ok (v);
ALTER TABLE pgd.ok ADD CONSTRAINT v_not_empty CHECK (v <> '');

SELECT count(*) AS findings_in_a_healthy_schema FROM check_promises('pgd');
SELECT promises_kept('pgd') AS all_promises_kept;

-- ===========================================================================
-- PROMISE 1: "this column is unique"
-- ===========================================================================
CREATE TABLE pgd.customers (id int, tax_id text);
INSERT INTO pgd.customers VALUES (1, 'dup'), (2, 'dup');

-- The real-world shape: a migration runs this and the error scrolls past in a
-- deploy log. CONCURRENTLY is what leaves the corpse behind.
CREATE UNIQUE INDEX CONCURRENTLY customers_tax_id_uk ON pgd.customers (tax_id);

-- THE PREMISE, not the detection: is uniqueness actually gone?
INSERT INTO pgd.customers VALUES (3, 'dup');
SELECT count(*) AS rows_with_the_same_tax_id FROM pgd.customers WHERE tax_id = 'dup';

SELECT kind, object, severity FROM check_promises('pgd') ORDER BY kind, object;

-- ===========================================================================
-- PROMISE 2: "this CHECK is guaranteed"
-- ===========================================================================
CREATE TABLE pgd.invoices (id int, amount numeric);
INSERT INTO pgd.invoices VALUES (1, -500);
ALTER TABLE pgd.invoices ADD CONSTRAINT amount_positive CHECK (amount > 0) NOT VALID;

SELECT count(*) AS rows_violating_the_check FROM pgd.invoices WHERE amount <= 0;

-- ===========================================================================
-- PROMISE 3: "the audit trigger is running"
-- ===========================================================================
CREATE TABLE pgd.audit_log (what text);
CREATE FUNCTION pgd.log_insert() RETURNS trigger LANGUAGE plpgsql AS
  $$ BEGIN INSERT INTO pgd.audit_log VALUES (TG_TABLE_NAME); RETURN NEW; END $$;
CREATE TRIGGER audit_insert AFTER INSERT ON pgd.invoices
  FOR EACH ROW EXECUTE FUNCTION pgd.log_insert();

INSERT INTO pgd.invoices VALUES (2, 100);
ALTER TABLE pgd.invoices DISABLE TRIGGER audit_insert;
INSERT INTO pgd.invoices VALUES (3, 200);

SELECT count(*) AS rows_inserted FROM pgd.invoices WHERE amount > 0;
SELECT count(*) AS rows_audited FROM pgd.audit_log;

-- ===========================================================================
-- PROMISE 4: "row level security protects this table"
-- ===========================================================================
CREATE TABLE pgd.tenant_data (tenant text, payload text);
ALTER TABLE pgd.tenant_data ENABLE ROW LEVEL SECURITY;
CREATE POLICY only_mine ON pgd.tenant_data
  USING (tenant = current_setting('app.tenant', true));

-- ===========================================================================
-- The whole report
-- ===========================================================================
SELECT kind, object, relation, severity FROM check_promises('pgd')
ORDER BY severity, kind, object;

SELECT promises_kept('pgd') AS all_promises_kept;

-- A gap alone must NOT turn the monitor red: a NOT VALID constraint is a
-- legitimate mid-migration state, and a check that is red on purpose gets
-- silenced -- taking the real breaches with it.
CREATE SCHEMA pgd2;
CREATE TABLE pgd2.t (id int, amount numeric);
CREATE UNIQUE INDEX t_id_uk ON pgd2.t (id);
INSERT INTO pgd2.t VALUES (1, -1);
ALTER TABLE pgd2.t ADD CONSTRAINT amount_pos CHECK (amount > 0) NOT VALID;
SELECT count(*) AS only_gaps FROM check_promises('pgd2');
SELECT promises_kept('pgd2') AS still_green_with_a_gap;

-- Fixing the promise must clear the finding: a checker that keeps complaining
-- after the fix is a checker that gets turned off.
ALTER TABLE pgd.invoices ENABLE TRIGGER audit_insert;
SELECT count(*) AS disabled_triggers FROM check_promises('pgd')
WHERE kind = 'disabled_trigger';

-- ===========================================================================
-- 0.2.12 -- invalid states that read as something they are not
-- ===========================================================================
CREATE SCHEMA pgd3;

-- A UNIQUE index created ON ONLY a partitioned table, one partition still without its index:
-- that partition takes duplicates, so it is a breach, not "new rows are checked".
CREATE TABLE pgd3.orders (id int, region text) PARTITION BY LIST (region);
CREATE TABLE pgd3.orders_north PARTITION OF pgd3.orders FOR VALUES IN ('north');
CREATE TABLE pgd3.orders_south PARTITION OF pgd3.orders FOR VALUES IN ('south');
CREATE UNIQUE INDEX orders_uk ON ONLY pgd3.orders (id, region);
CREATE UNIQUE INDEX orders_north_uk ON pgd3.orders_north (id, region);
ALTER INDEX pgd3.orders_uk ATTACH PARTITION pgd3.orders_north_uk;
INSERT INTO pgd3.orders VALUES (1, 'south'), (1, 'south');
SELECT count(*) AS duplicates_in_the_partition_without_index
  FROM pgd3.orders WHERE id = 1 AND region = 'south';
SELECT kind, severity, detail FROM check_promises('pgd3') WHERE relation = 'pgd3.orders';

-- What a failed REINDEX CONCURRENTLY leaves: an invalid copy of an index that still works.
-- Made here with CREATE INDEX CONCURRENTLY, which leaves the same catalog state on 11.
CREATE FUNCTION pgd3.code_of(int) RETURNS int LANGUAGE sql IMMUTABLE AS 'select $1';
CREATE TABLE pgd3.items (n int);
INSERT INTO pgd3.items SELECT g FROM generate_series(1, 5) g;
CREATE UNIQUE INDEX items_uk ON pgd3.items (pgd3.code_of(n));
CREATE OR REPLACE FUNCTION pgd3.code_of(int) RETURNS int LANGUAGE plpgsql IMMUTABLE
  AS 'begin if $1 = 3 then raise exception ''no code for 3''; end if; return $1; end';
CREATE UNIQUE INDEX CONCURRENTLY items_uk_ccnew ON pgd3.items (pgd3.code_of(n));
INSERT INTO pgd3.items VALUES (1);
SELECT kind, severity, detail FROM check_promises('pgd3') WHERE relation = 'pgd3.items';

-- The recheck trigger of a DEFERRABLE UNIQUE, disabled: duplicates are committed. The
-- object is not shown: the name of an internal trigger carries an OID.
CREATE TABLE pgd3.seats (seat int UNIQUE DEFERRABLE INITIALLY DEFERRED);
ALTER TABLE pgd3.seats DISABLE TRIGGER ALL;
INSERT INTO pgd3.seats VALUES (7), (7);
SELECT count(*) AS seats_taken_twice FROM pgd3.seats WHERE seat = 7;
SELECT kind, severity, detail FROM check_promises('pgd3') WHERE relation = 'pgd3.seats';

-- ===========================================================================
-- 0.2.0 -- THE SCANNER'S MEMORY
--
-- Everything above answers "what is broken NOW". The three questions a
-- stateless scanner CANNOT answer, and that decide the criterion declared
-- before this port was written:
--   1. when it was last scanned
--   2. what it said the previous time
--   3. whether anyone ever scanned it
-- The third is the one that matters: without state, "clean" and "nobody looked" give the
-- SAME empty result, and an empty result reads as a clean bill of health.
-- ===========================================================================

-- Without pg_living_assertions, watch() says what it needs (0.2.10) instead of failing on a
-- schema that does not exist.
SELECT promise_guard.watch('pgd2');
CREATE EXTENSION pg_living_assertions;

-- QUESTION 3, in the direction nobody tests: before anything is registered, the
-- answer is not "clean", it is "nothing is watching".
SELECT living_assertions.state('promises:pgd2') AS before_watching;

SELECT promise_guard.watch('pgd2') > 0 AS watched;
SELECT living_assertions.state('promises:pgd2') AS with_only_a_gap;

-- QUESTION 1: the age travels with the verdict.
SELECT name, state, age IS NOT NULL AS carries_its_age
  FROM living_assertions.status WHERE name = 'promises:pgd2';

-- The scanner finds a real BREACH: an invalid UNIQUE index is
-- exactly the case in the header -- the catalog says UNIQUE and the
-- duplicates go in without an error or a line of log.
-- Both flags, as a CREATE UNIQUE INDEX CONCURRENTLY that failed on duplicates leaves them
-- (measured: indisvalid = false, indisready = false, and duplicates go in). An index that is
-- invalid but READY does enforce uniqueness for new rows; that one is a gap (0.2.8).
UPDATE pg_index SET indisvalid = false, indisready = false
 WHERE indexrelid = 'pgd2.t_id_uk'::regclass;

SELECT living_assertions.run('promises:pgd2') IS NOT NULL AS rescanned;
SELECT state, detail FROM living_assertions.status WHERE name = 'promises:pgd2';

-- QUESTION 2: what it said the previous time. This is what 0.1.0 could not answer
-- in any way, because it stored nothing.
SELECT count(*) AS times_scanned,
       count(*) FILTER (WHERE state = 'holds')  AS times_clean,
       count(*) FILTER (WHERE state = 'broken') AS times_with_a_breach
  FROM living_assertions.checks c
  JOIN living_assertions.assertions a ON a.id = c.assertion
 WHERE a.name = 'promises:pgd2';

DROP SCHEMA pgd CASCADE;
DROP SCHEMA pgd2 CASCADE;
DROP EXTENSION pg_promise_guard;
DROP EXTENSION pg_living_assertions CASCADE;
