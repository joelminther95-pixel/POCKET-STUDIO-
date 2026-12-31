// SQLite is accessed through one Durable Object. No await inside a transaction.
const now = () => Math.floor(Date.now() / 1000);
const random = () =>
  crypto.randomUUID().replaceAll("-", "") +
  crypto.randomUUID().replaceAll("-", "");
const digest = async (text) =>
  Array.from(
    new Uint8Array(
      await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)),
    ),
    (x) => x.toString(16).padStart(2, "0"),
  ).join("");
const valid = (value) =>
  typeof value === "string" && /^[a-f0-9]{64}$/.test(value);
const costs = Object.freeze({ cut: 1, shorts: 1, captions: 1, script: 1 });
class Denied extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}
function requireOK(test, status = 400, message = "Ungültige Anfrage.") {
  if (!test) throw new Denied(status, message);
}

export class Store {
  constructor(query, transaction) {
    this.q = query;
    this.tx = transaction;
    for (const sql of [
      "CREATE TABLE IF NOT EXISTS accounts (id TEXT PRIMARY KEY, owner INTEGER NOT NULL, balance INTEGER NOT NULL CHECK(balance>=0), session TEXT UNIQUE, expires INTEGER NOT NULL)",
      "CREATE UNIQUE INDEX IF NOT EXISTS sole_owner ON accounts(owner) WHERE owner=1",
      "CREATE TABLE IF NOT EXISTS invites (id TEXT PRIMARY KEY, hash TEXT UNIQUE, label TEXT, created INTEGER, expires INTEGER, used INTEGER, revoked INTEGER)",
      "CREATE TABLE IF NOT EXISTS setup (id INTEGER PRIMARY KEY CHECK(id=1), hash TEXT, expires INTEGER)",
      "CREATE TABLE IF NOT EXISTS ledger (id INTEGER PRIMARY KEY, account TEXT, event TEXT, delta INTEGER, action TEXT, stamp INTEGER, UNIQUE(account,event))",
      "CREATE TABLE IF NOT EXISTS sources (account TEXT, hash TEXT, PRIMARY KEY(account,hash))",
      "CREATE TABLE IF NOT EXISTS reservations (account TEXT, event TEXT, action TEXT, project TEXT, expires INTEGER, PRIMARY KEY(account,event))",
      "CREATE TABLE IF NOT EXISTS assisted (account TEXT, project TEXT, PRIMARY KEY(account,project))",
      "CREATE TABLE IF NOT EXISTS limits (id TEXT PRIMARY KEY, count INTEGER, expires INTEGER)",
    ])
      query(sql);
  }
  limit(ip) {
    const t = now();
    this.q("DELETE FROM limits WHERE expires<=?", t);
    this.q(
      "INSERT INTO limits VALUES(?,1,?) ON CONFLICT(id) DO UPDATE SET count=count+1",
      ip,
      t + 60,
    );
    requireOK(
      this.q("SELECT count FROM limits WHERE id=?", ip)[0].count <= 90,
      429,
      "Zu viele Anfragen. Bitte kurz warten.",
    );
  }
  apply(path, body, keys) {
    const q = this.q,
      t = now();
    const first = (sql, ...args) => q(sql, ...args)[0];
    return this.tx(() => {
      q("DELETE FROM reservations WHERE expires<=?", t);
      if (path === "setup") {
        requireOK(keys.operator, 403, "Einrichtung verweigert.");
        requireOK(
          !first("SELECT id FROM accounts WHERE owner=1"),
          409,
          "Owner bereits aktiviert.",
        );
        q("INSERT OR REPLACE INTO setup VALUES(1,?,?)", keys.newHash, t + 600);
        return { code: keys.fresh };
      }
      let account,
        extra = {};
      if (path === "activate") {
        requireOK(valid(body.code));
        const owner = first(
          "SELECT id FROM setup WHERE hash=? AND expires>?",
          keys.code,
          t,
        );
        const invite = first(
          "SELECT id FROM invites WHERE hash=? AND expires>? AND used IS NULL AND revoked IS NULL",
          keys.code,
          t,
        );
        requireOK(
          owner || invite,
          403,
          "Code ungültig, abgelaufen oder bereits verwendet.",
        );
        const id = owner ? "joel" : invite.id;
        if (owner) q("DELETE FROM setup");
        else q("UPDATE invites SET used=?,hash=NULL WHERE id=?", t, id);
        q(
          "INSERT INTO accounts VALUES(?,?,?,?,?)",
          id,
          owner ? 1 : 0,
          0,
          keys.newHash,
          t + 90 * 86400,
        );
        account = first("SELECT * FROM accounts WHERE id=?", id);
        extra.token = keys.fresh;
      } else {
        account = first(
          "SELECT * FROM accounts WHERE session=? AND expires>?",
          keys.session,
          t,
        );
        requireOK(account, 401, "Sitzung abgelaufen oder Zugang gesperrt.");
      }
      const { id, owner } = account;
      // Extend active device sessions. Explicit replacement invalidates the old token.
      q("UPDATE accounts SET expires=? WHERE id=?", t + 90 * 86400, id);
      const held = () =>
        first("SELECT COUNT(*) AS n FROM reservations WHERE account=?", id).n;
      const record = (event, delta, action) => {
        q(
          "INSERT INTO ledger(account,event,delta,action,stamp) VALUES(?,?,?,?,?)",
          id,
          event,
          delta,
          action,
          t,
        );
        q("UPDATE accounts SET balance=balance+? WHERE id=?", delta, id);
      };
      switch (path) {
        case "me":
        case "activate":
          break;
        case "invite": {
          requireOK(owner, 403, "Nur für Joel.");
          const label =
            typeof body.label === "string"
              ? body.label.trim().slice(0, 60)
              : "";
          q(
            "INSERT INTO invites VALUES(?,?,?,?,?,NULL,NULL)",
            crypto.randomUUID(),
            keys.newHash,
            label,
            t,
            t + 7 * 86400,
          );
          extra.code = keys.fresh;
          break;
        }
        case "revoke": {
          requireOK(owner, 403, "Nur für Joel.");
          requireOK(
            typeof body.id === "string" &&
              first("SELECT id FROM invites WHERE id=?", body.id),
            404,
          );
          q("UPDATE invites SET revoked=?,hash=NULL WHERE id=?", t, body.id);
          q("UPDATE accounts SET session=NULL WHERE id=? AND owner=0", body.id);
          break;
        }
        case "list": {
          requireOK(owner, 403, "Nur für Joel.");
          const offset = Number(body.offset || 0);
          requireOK(Number.isSafeInteger(offset) && offset >= 0);
          extra.invites = q(
            "SELECT id,label,created,expires,used,revoked FROM invites ORDER BY created DESC,rowid DESC LIMIT 50 OFFSET ?",
            offset,
          );
          break;
        }
        case "reserve":
        case "cancel":
        case "commit": {
          requireOK(
            typeof body.event === "string" &&
              /^[0-9a-f-]{36}$/i.test(body.event),
          );
          const event = "ai:" + body.event;
          const done = first(
            "SELECT action FROM ledger WHERE account=? AND event=?",
            id,
            event,
          );
          if (done) {
            requireOK(path === "commit", 409, "Aktion bereits abgeschlossen.");
            break;
          }
          const ticket = first(
            "SELECT * FROM reservations WHERE account=? AND event=?",
            id,
            event,
          );
          if (path === "reserve") {
            requireOK(
              typeof body.action === "string" &&
                Object.hasOwn(costs, body.action),
            );
            requireOK(
              body.action === "script" ||
                (typeof body.project === "string" &&
                  /^[a-f0-9-]{36}$/i.test(body.project)),
            );
            if (ticket) {
              requireOK(ticket.action === body.action);
              break;
            }
            requireOK(
              owner || account.balance - held() >= costs[body.action],
              402,
              "Für diese Aktion fehlt ein Credit.",
            );
            q(
              "INSERT INTO reservations VALUES(?,?,?,?,?)",
              id,
              event,
              body.action,
              body.project || "",
              t + 7200,
            );
          } else {
            if (path === "commit") {
              requireOK(ticket, 409, "Reservierung abgelaufen.");
              if (ticket.project)
                q(
                  "INSERT OR IGNORE INTO assisted VALUES(?,?)",
                  id,
                  ticket.project.toLowerCase(),
                );
              record(event, owner ? 0 : -costs[ticket.action], ticket.action);
            }
            q(
              "DELETE FROM reservations WHERE account=? AND event=?",
              id,
              event,
            );
          }
          break;
        }
        case "reward": {
          requireOK(
            typeof body.project === "string" &&
              /^[a-f0-9-]{36}$/i.test(body.project),
          );
          requireOK(
            !first(
              "SELECT 1 FROM assisted WHERE account=? AND project=?",
              id,
              body.project.toLowerCase(),
            ),
            409,
            "KI in diesem Projekt bereits eingesetzt.",
          );
          const hashes = body.sources;
          requireOK(
            Array.isArray(hashes) &&
              hashes.length > 0 &&
              hashes.length <= 128 &&
              hashes.every(valid) &&
              valid(body.output),
          );
          requireOK(
            body.manual === true &&
              body.assisted === false &&
              body.output !== "" &&
              Number.isFinite(body.seconds) &&
              body.seconds >= 0.2,
          );
          const duplicate = hashes
            .concat(body.output)
            .some((h) =>
              first("SELECT 1 FROM sources WHERE account=? AND hash=?", id, h),
            );
          if (duplicate) {
            extra.notice =
              "Für dieses Material wurde bereits ein Credit vergeben.";
            break;
          }
          const earned = first(
            "SELECT count(*) AS n FROM ledger WHERE account=? AND action='manual' AND stamp>?",
            id,
            t - 86400,
          ).n;
          requireOK(
            owner || earned < 10,
            429,
            "Zehn Prämien in 24 Stunden erreicht.",
          );
          for (const hash of new Set([...hashes, body.output]))
            q("INSERT INTO sources VALUES(?,?)", id, hash);
          record("export:" + body.output, owner ? 0 : 1, "manual");
          extra.notice = owner
            ? "Export erfasst."
            : "Manueller Export · +1 Credit";
          break;
        }
        default:
          throw new Denied(404, "Unbekannte Aktion.");
      }
      const offset = path === "me" ? Number(body.offset || 0) : 0;
      requireOK(Number.isSafeInteger(offset) && offset >= 0);
      const history = q(
        "SELECT id,action,delta,stamp FROM ledger WHERE account=? ORDER BY id DESC LIMIT 50 OFFSET ?",
        id,
        offset,
      );
      const balance =
        first("SELECT balance FROM accounts WHERE id=?", id).balance - held();
      return { id, owner: !!owner, balance, history, costs, ...extra };
    });
  }
}
export async function handle(store, request, secret) {
  const reply = (value, status = 200) =>
    Response.json(value, { status, headers: { "Cache-Control": "no-store" } });
  try {
    requireOK(request.method === "POST", 405);
    const ip = request.headers.get("CF-Connecting-IP") || "local";
    store.limit(await digest(ip));
    const path = new URL(request.url).pathname.slice(1);
    requireOK(
      request.headers.get("content-type")?.startsWith("application/json"),
    );
    const length = Number(request.headers.get("content-length"));
    requireOK(length > 0 && length <= 16384, 413);
    const body = await request.json();
    requireOK(body && typeof body === "object" && !Array.isArray(body));
    const auth = request.headers.get("authorization") || "";
    const raw = auth.startsWith("Bearer ") ? auth.slice(7) : "";
    const fresh = random();
    const session = await digest(raw);
    const operator =
      valid(secret) && valid(raw) && session === (await digest(secret));
    const keys = {
      operator,
      session,
      fresh,
      newHash: await digest(fresh),
      code: await digest(String(body.code || "")),
    };
    return reply(store.apply(path, body, keys));
  } catch (e) {
    if (e instanceof Denied) return reply({ message: e.message }, e.status);
    return reply({ message: "Anfrage konnte nicht verarbeitet werden." }, 500);
  }
}
