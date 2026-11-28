-- The comment \dx shows comes from the control file at CREATE EXTENSION and, from
-- 0.2.12 on, from the update script as well. An installation of 0.2.11 or earlier has the
-- comment 0.2.11 shipped with; set it by hand here, then update.
CREATE EXTENSION pg_promise_guard VERSION '0.2.11';
COMMENT ON EXTENSION pg_promise_guard IS
    'Find the guarantees your schema claims to give and silently stopped giving';
ALTER EXTENSION pg_promise_guard UPDATE;
SELECT obj_description(oid, 'pg_extension') AS comment_after_update
  FROM pg_extension WHERE extname = 'pg_promise_guard';
DROP EXTENSION pg_promise_guard;
