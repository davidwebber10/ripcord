/**
 * Run with Node.js 20+ after starting Ripcord.
 * node examples/client.mjs
 * node examples/client.mjs <previous-request-key>    # reconnect to this same job
 */
import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { request } from "node:http";
import { homedir } from "node:os";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";

const socketPath = join(homedir(), ".ripcord", "api.sock");
const key = process.argv[2] || randomUUID();

function api(path, body) {
  const headers = body ? {
    "Content-Type": "application/json",
    "Content-Length": Buffer.byteLength(body),
    "Idempotency-Key": key
  } : {};
  return new Promise((resolve, reject) => {
    const req = request({ socketPath, path, headers, method: body ? "POST" : "GET" }, res => {
      let text = "";
      res.setEncoding("utf8");
      res.on("data", chunk => { text += chunk; });
      res.on("error", reject);
      res.on("end", () => {
        if (res.statusCode >= 400) return reject(new Error(text));
        try {
          resolve(res.headers["content-type"]?.startsWith("application/json") ? JSON.parse(text) : text);
        } catch (error) { reject(error); }
      });
    });
    req.on("error", reject);
    req.setTimeout(15000, () => req.destroy(new Error("Ripcord request timed out")));
    req.end(body);
  });
}

const payload = await readFile(new URL("./negative.json", import.meta.url), "utf8");
console.error("Request key", key);
let job = await api("/v1/jobs", payload);
console.error("Job ID", job.id);
const jobPath = "/v1/jobs/" + encodeURIComponent(job.id);
while (["starting", "running"].includes(job.state)) {
  await wait(1000);
  job = await api(jobPath);
}
if (job.state !== "completed") throw new Error(job.state + " — " + job.detail);
process.stdout.write(await api(jobPath + "/report"));
