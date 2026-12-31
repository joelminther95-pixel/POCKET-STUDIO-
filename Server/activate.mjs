// Run from Joel's private terminal. Never paste the output in a ticket or build log.
const origin = new URL(process.argv[2]);
const secret = process.env.SETUP_SECRET;
if (origin.protocol !== "https:" || !/^[0-9a-f]{64}$/.test(secret || ""))
  throw Error("HTTPS und SETUP_SECRET erforderlich.");
const res = await fetch(new URL("/setup", origin), {
  method: "POST",
  redirect: "error",
  headers: {
    Authorization: "Bearer " + secret,
    "Content-Type": "application/json",
  },
  body: "{}",
});
const data = await res.json();
if (!res.ok) throw Error(data.message);
console.log("Privater Owner-Code · 10 Minuten gültig\n" + data.code);
