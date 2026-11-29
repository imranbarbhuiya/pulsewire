DO $migration$
BEGIN
CREATE TABLE IF NOT EXISTS batches (
  id uuid PRIMARY KEY,
  digest text NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  sync_timestamp timestamptz NOT NULL,
  timezone text NOT NULL,
  enabled_metrics jsonb
);

ALTER TABLE batches ADD COLUMN IF NOT EXISTS estimates jsonb;
CREATE INDEX IF NOT EXISTS batches_received ON batches (received_at DESC);
CREATE INDEX IF NOT EXISTS batches_estimates_received ON batches (received_at DESC) WHERE estimates IS NOT NULL;

CREATE TABLE IF NOT EXISTS samples (
  type text NOT NULL,
  id uuid NOT NULL,
  timestamp timestamptz,
  data jsonb,
  deleted boolean NOT NULL DEFAULT false,
  PRIMARY KEY (type, id)
);
CREATE INDEX IF NOT EXISTS samples_history ON samples (timestamp, id) WHERE NOT deleted;
CREATE INDEX IF NOT EXISTS samples_latest ON samples (type, timestamp DESC, id DESC) WHERE NOT deleted;
ALTER TABLE samples ADD COLUMN IF NOT EXISTS revision bigint NOT NULL DEFAULT 0;
CREATE INDEX IF NOT EXISTS samples_changes ON samples (revision, id, type);

CREATE TABLE IF NOT EXISTS events (
  sequence bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  id uuid NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  data jsonb NOT NULL
);

CREATE TABLE IF NOT EXISTS subscriptions (
  id text PRIMARY KEY,
  url text NOT NULL,
  secret text NOT NULL,
  metrics jsonb NOT NULL,
  expires_at timestamptz NOT NULL
);

CREATE TABLE IF NOT EXISTS deliveries (
  event_id uuid NOT NULL REFERENCES events(id) ON DELETE CASCADE,
  target text NOT NULL,
  attempts integer NOT NULL DEFAULT 0,
  next_attempt timestamptz NOT NULL DEFAULT now(),
  lease uuid,
  completed boolean NOT NULL DEFAULT false,
  last_status integer,
  PRIMARY KEY (event_id, target)
);

CREATE TABLE IF NOT EXISTS delivery_gate (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  next_grok_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO delivery_gate(id) VALUES(true) ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS context_notes (
  id uuid PRIMARY KEY,
  timestamp timestamptz NOT NULL,
  tags jsonb NOT NULL DEFAULT '[]'::jsonb,
  note text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS context_notes_timestamp ON context_notes (timestamp DESC, id DESC);

CREATE OR REPLACE FUNCTION ingest_health(batch_id uuid, body_hash text, payload jsonb, grok_enabled boolean)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  inserted_id uuid;
  existing_hash text;
  changed_types jsonb;
  event_data jsonb;
  new_revision bigint := 0;
BEGIN
  PERFORM id FROM delivery_gate WHERE id FOR UPDATE;
  INSERT INTO batches(id, digest, sync_timestamp, timezone, enabled_metrics, estimates)
  VALUES(batch_id, body_hash, (payload->>'syncTimestamp')::timestamptz,
         payload->>'deviceTimezone', payload->'enabledMetrics', payload->'estimates')
  ON CONFLICT DO NOTHING RETURNING id INTO inserted_id;
  IF inserted_id IS NULL THEN
    SELECT digest INTO existing_hash FROM batches WHERE id = batch_id;
    RETURN jsonb_build_object('duplicate', true, 'conflict', existing_hash <> body_hash);
  END IF;

  IF jsonb_array_length(payload->'samples') + jsonb_array_length(payload->'deletedSamples') > 0 OR payload ? 'estimates' THEN
    SELECT COALESCE(jsonb_agg(DISTINCT item->>'type'), '[]'::jsonb) INTO changed_types
    FROM jsonb_array_elements((payload->'samples') || (payload->'deletedSamples')) item;
    event_data := jsonb_build_object('batchId', batch_id, 'metrics', changed_types,
      'sampleCount', jsonb_array_length(payload->'samples'),
      'deletionCount', jsonb_array_length(payload->'deletedSamples'), 'estimatesUpdated', payload ? 'estimates');
    INSERT INTO events(id, data) VALUES(batch_id, event_data) RETURNING sequence INTO new_revision;
  END IF;

  INSERT INTO samples(type, id, timestamp, data, revision)
  SELECT item->>'type', (item->>'id')::uuid, (item->>'timestamp')::timestamptz, item, new_revision
  FROM jsonb_array_elements(payload->'samples') item
  ON CONFLICT (type, id) DO UPDATE SET timestamp = EXCLUDED.timestamp, data = EXCLUDED.data, revision = EXCLUDED.revision
  WHERE NOT samples.deleted;

  INSERT INTO samples(type, id, deleted, revision)
  SELECT item->>'type', (item->>'id')::uuid, true, new_revision
  FROM jsonb_array_elements(payload->'deletedSamples') item
  ON CONFLICT (type, id) DO UPDATE SET deleted = true, data = NULL, timestamp = NULL, revision = EXCLUDED.revision;

  IF new_revision > 0 THEN
    IF grok_enabled THEN
      INSERT INTO deliveries(event_id, target) VALUES(batch_id, 'grok');
    END IF;
    INSERT INTO deliveries(event_id, target)
    SELECT batch_id, id FROM subscriptions
    WHERE expires_at > now() AND (metrics = '[]'::jsonb OR metrics ?| ARRAY(SELECT jsonb_array_elements_text(changed_types)));
  END IF;
  RETURN jsonb_build_object('duplicate', false, 'conflict', false);
END;
$$;
END;
$migration$;
