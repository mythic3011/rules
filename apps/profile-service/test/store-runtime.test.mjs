import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { getPlatformProxy } from "wrangler";

import worker from "../worker/index.mjs";
import { createProfile, getManagedProfile, getProfileByReadToken, updateManagedProfile } from "../worker/store.mjs";

test("profile update responses retain their own committed revision across an intervening write", async (t) => {
  const platform = await getPlatformProxy({
    configPath: fileURLToPath(new URL("../wrangler.jsonc", import.meta.url)),
    persist: false,
  });
  t.after(() => platform.dispose());
  const db = platform.env.DB;
  const migrationsDir = new URL("../migrations/", import.meta.url);
  for (const name of readdirSync(migrationsDir).filter((file) => file.endsWith(".sql")).sort()) {
    const migration = readFileSync(new URL(name, migrationsDir), "utf8");
    for (const sql of migration.split(";").map((statement) => statement.trim()).filter(Boolean)) {
      await db.prepare(sql).run();
    }
  }
  const droppedIdx = await db
    .prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'profiles_read_token_hash_idx'")
    .first();
  assert.equal(droppedIdx, null);
  const environment = { DB: db };
  const saved = await createProfile(environment, { baseProfile: "ai-balanced" });
  const firstSpec = { baseProfile: "ai-balanced", disabledNodeRegions: ["jp"] };
  const nextSpec = { baseProfile: "ai-balanced", disabledNodeRegions: ["us"] };
  let interveningWrites = 0;
  const interleavingEnvironment = {
    DB: {
      prepare(sql) {
        const prepared = db.prepare(sql);
        if (!sql.includes("SET spec_json")) return prepared;
        return {
          bind(...args) {
            const bound = prepared.bind(...args);
            const execute = async (method) => {
              const result = await bound[method]();
              if (interveningWrites++ === 0) {
                await updateManagedProfile(environment, saved.id, saved.manageToken, nextSpec);
              }
              return result;
            };
            return { run: () => execute("run"), first: () => execute("first") };
          },
        };
      },
    },
  };
  const response = await worker.fetch(new Request(`https://rules.example/api/v1/profiles/${saved.id}`, {
    method: "PUT",
    headers: { "content-type": "application/json", authorization: `Bearer ${saved.manageToken}` },
    body: JSON.stringify({ spec: firstSpec }),
  }), interleavingEnvironment);
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.revision, 2);
  assert.deepEqual(body.spec.disabledNodeRegions, ["jp"]);
  const latest = await getManagedProfile(environment, saved.id, saved.manageToken);
  assert.equal(latest.revision, 3);
  assert.deepEqual(JSON.parse(latest.spec_json).disabledNodeRegions, ["us"]);
  assert.equal(interveningWrites, 1);

  const denied = await updateManagedProfile(environment, saved.id, saved.readToken, firstSpec);
  assert.equal(denied, null);
  assert.equal((await getManagedProfile(environment, saved.id, saved.manageToken)).revision, 3);

  const byReadToken = await getProfileByReadToken(environment, saved.readToken);
  assert.equal(byReadToken.id, saved.id);

  const matchUpdate = await worker.fetch(new Request(`https://rules.example/api/v1/profiles/${saved.id}`, {
    method: "PUT",
    headers: { "content-type": "application/json", authorization: `Bearer ${saved.manageToken}` },
    body: JSON.stringify({ expectedRevision: 3, spec: firstSpec }),
  }), environment);
  assert.equal(matchUpdate.status, 200);
  assert.equal((await matchUpdate.json()).revision, 4);

  const staleUpdate = await worker.fetch(new Request(`https://rules.example/api/v1/profiles/${saved.id}`, {
    method: "PUT",
    headers: { "content-type": "application/json", authorization: `Bearer ${saved.manageToken}` },
    body: JSON.stringify({ expectedRevision: 3, spec: nextSpec }),
  }), environment);
  assert.equal(staleUpdate.status, 409);
  const staleBody = await staleUpdate.json();
  assert.equal(staleBody.error, "revision_conflict");
  assert.equal(staleBody.currentRevision, 4);

  const badRevision = await worker.fetch(new Request(`https://rules.example/api/v1/profiles/${saved.id}`, {
    method: "PUT",
    headers: { "content-type": "application/json", authorization: `Bearer ${saved.manageToken}` },
    body: JSON.stringify({ expectedRevision: 0, spec: nextSpec }),
  }), environment);
  assert.equal(badRevision.status, 400);
  assert.equal((await badRevision.json()).error, "invalid_expected_revision");

  const wrongTokenConflict = await worker.fetch(new Request(`https://rules.example/api/v1/profiles/${saved.id}`, {
    method: "PUT",
    headers: { "content-type": "application/json", authorization: `Bearer ${saved.readToken}` },
    body: JSON.stringify({ expectedRevision: 4, spec: nextSpec }),
  }), environment);
  assert.equal(wrongTokenConflict.status, 404);
  assert.equal((await wrongTokenConflict.json()).error, "not_found");
});
