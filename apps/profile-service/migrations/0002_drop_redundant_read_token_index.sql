-- read_token_hash already has a UNIQUE constraint in 0001_profiles.sql,
-- which creates an implicit SQLite unique index.
DROP INDEX IF EXISTS profiles_read_token_hash_idx;
