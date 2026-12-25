// Discover the locally open workspace without access to the application's owner key.
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { homedir } from "node:os";
import { deskClient, literalOrigin } from "./desk-tools.mjs";

export function activeDeskClient(file = join(process.env.XDG_DATA_HOME ||
  join(homedir(), ".local", "share"), "coursive", "active-desk.json")) {
  let session, pair, submitted = false;
  let queue = Promise.resolve();
  async function invoke(name, args, signal) {
    signal?.throwIfAborted();
    let link;
    try { link = JSON.parse(await readFile(file, "utf8")); }
    catch { throw new Error("请先在 Coursive 中打开一张画布"); }
    const origin=literalOrigin(link.url);
    if (!link.pair) throw new Error("无效的本机画布连接");
    const firstPage = name === "canvas_map" && !args.offset;
    if (!session || pair !== link.pair || (submitted && firstPage)) {
      if (!firstPage) throw new Error("请先读取当前画布地图，再使用其中的地址");
      const response = await fetch(new URL("/desk/attach",origin), {
        method:"POST", redirect:"error", signal, headers:{Authorization:"Bearer "+link.pair},
      });
      if (!response.ok) throw new Error("画布连接已结束，请重新打开画布后读取地图");
      const grant = await response.json();
      session = deskClient(origin, grant.key);
      pair = link.pair;
      submitted = false;
    }
    try {
      const result = await session(name,args,signal);
      if (name === "propose") submitted = true;
      return result;
    } catch (e) {
      if (e.status === 401) session = null;
      throw e;
    }
  }
  return (name,args,signal) => {
    const pending = queue.then(() => invoke(name,args,signal));
    // Only the queue tail recovers. The caller receives the original failure.
    queue = pending.catch(() => {});
    return pending;
  };
}
