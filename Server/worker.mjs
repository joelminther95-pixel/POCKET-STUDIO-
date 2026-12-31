import { DurableObject } from "cloudflare:workers";
import { Store, handle } from "./store.mjs";

export class Studio extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.store = new Store(
      (q, ...args) => ctx.storage.sql.exec(q, ...args).toArray(),
      (fn) => ctx.storage.transactionSync(fn),
    );
  }
  async fetch(request) {
    return handle(this.store, request, this.env.SETUP_SECRET);
  }
}
export default {
  async fetch(request, env) {
    if (new URL(request.url).protocol !== "https:")
      return new Response(null, { status: 403 });
    const id = env.STUDIO.idFromName("studio-v1");
    return env.STUDIO.get(id).fetch(request);
  },
};
