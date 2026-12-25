import { execFile } from "node:child_process";
import { randomBytes } from "node:crypto";
import { cp, lstat, mkdir, readFile, rm } from "node:fs/promises";
import { isAbsolute, join } from "node:path";
import { promisify } from "node:util";
import { hostSupportsApi } from "../plugin-manifest.mjs";
import { HOST_API_VERSION, CATEGORIES, bad, ID, MAX_CATALOG_BYTES, MAX_CATALOG_ENTRIES } from "./policy.mjs";
import { compareVersions, publicManifest } from "./manifest.mjs";
import { packageIndex, verifyFiles, missingGrants, checkVersion, webIndex } from "./assets.mjs";

async function readCapped(res, max) {
	if (Number(res.headers.get("content-length")) > max) throw new Error("目录过大");
	const chunks = [];
	let n = 0;
	for await (const chunk of res.body ?? []) {
		n += chunk.byteLength;
		if (n > max) throw new Error("目录过大");
		chunks.push(chunk);
	}
	return Buffer.concat(chunks).toString("utf8");
}
export const execFileP = promisify(execFile);

export class CatalogService {
	constructor(host) { this.host = host; }
	async officialCatalog() {
		const c = JSON.parse(await readFile(join(this.host.bundledDir, "catalog.json"), "utf8"));
		const out = [];
		for (const e of c.plugins ?? []) {
			try {
				const m = await this.host.readManifest(join(this.host.bundledDir, e.source));
				out.push({ ...publicManifest(m), source: `bundled:${e.source.replace(/^\.\//, "")}`, official: true, featured: e.featured === true, catalog: c.name ?? "official" });
			} catch (err) {
				console.error(`official plugin ${e.source}: ${err.message}`);
			}
		}
		return out;
	}

	/**
	 * The plugins of the signed plugin index that run here, newest version this
	 * host supports. The daemon verifies the index; community plugins in it are
	 * reviewed before they are listed, so they install without 允许第三方插件.
	 */
	async indexCatalog() {
		const data = await this.host.daemon("GET", "/api/plugins/index");
		const out = [];
		for (const e of Array.isArray(data?.plugins) ? data.plugins : []) {
			if (!ID.test(e.id ?? "")) continue;
			const v = (Array.isArray(e.versions) ? e.versions : [])
				.filter((x) => typeof x?.version === "string" && hostSupportsApi(x.engine, HOST_API_VERSION))
				.sort((a, b) => compareVersions(b.version, a.version))[0];
			if (!v) continue;
			const official = e.official === true;
			out.push({
				id: e.id,
				version: v.version,
				title: String(e.title ?? e.id).slice(0, 24),
				summary: String(e.summary ?? "").slice(0, 80),
				icon: /^[a-z_0-9]{1,40}$/.test(e.icon ?? "") ? e.icon : "extension",
				categories: (Array.isArray(e.categories) ? e.categories : []).filter((x) => x in CATEGORIES),
				author: String(e.author ?? ""),
				homepage: typeof e.homepage === "string" && e.homepage.startsWith("https://") ? e.homepage : undefined,
				source: `index:${e.id}@${v.version}`,
				official,
				community: !official,
				catalog: official ? "official" : "社区插件",
			});
		}
		return { entries: out, notice: typeof data?.notice === "string" ? data.notice : "" };
	}

	/** Every catalog's plugins with install state; user catalogs that fail to load are reported. */
	async catalog() {
		const entries = await this.host.officialCatalog();
		const errors = [];
		let index = { notice: "", error: "" };
		try {
			const listed = await this.host.indexCatalog();
			index.notice = listed.notice;
			for (const e of listed.entries) if (!entries.some((x) => x.id === e.id)) entries.push(e);
		} catch (err) {
			index.error = String(err?.message ?? err).slice(0, 200);
		}
		for (const c of this.host.state.catalogs) {
			try {
				const res = await this.host.fetch(c.url, { signal: AbortSignal.timeout(15_000) });
				if (!res.ok) throw new Error(`HTTP ${res.status}`);
				const data = JSON.parse(await readCapped(res, MAX_CATALOG_BYTES));
				for (const e of (Array.isArray(data.plugins) ? data.plugins : []).slice(0, MAX_CATALOG_ENTRIES)) {
					if (!ID.test(e.id ?? "") || typeof e.source !== "string" || entries.some((x) => x.id === e.id)) continue;
					entries.push({
						id: e.id,
						version: String(e.version ?? ""),
						title: String(e.title ?? e.id).slice(0, 24),
						summary: String(e.summary ?? "").slice(0, 80),
						icon: /^[a-z_0-9]{1,40}$/.test(e.icon ?? "") ? e.icon : "extension",
						categories: (e.categories ?? []).filter((x) => x in CATEGORIES),
						author: String(e.author ?? data.owner?.name ?? ""),
						source: e.source,
						official: false,
						catalog: String(data.name ?? c.url),
					});
				}
			} catch (err) {
				errors.push({ url: c.url, error: err.message });
			}
		}
		return {
			allow_third_party: this.host.state.allow_third_party,
			catalogs: this.host.state.catalogs,
			errors,
			index,
			plugins: entries.map((e) => {
				const s = this.host.state.plugins[e.id];
				return { ...e, installed: s ? { version: s.version, enabled: s.enabled } : null, update: s && e.version && compareVersions(e.version, s.version) > 0 };
			}),
		};
	}

	async addCatalog(url) {
		let u;
		const gh = /^([\w.-]+)\/([\w.-]+)$/.exec(String(url ?? "").trim());
		try {
			u = new URL(gh ? `https://raw.githubusercontent.com/${gh[1]}/${gh[2]}/HEAD/coursive-catalog.json` : url);
		} catch {
			throw bad("目录地址应为 https:// 链接或 owner/repo");
		}
		if (u.protocol !== "https:") throw bad("目录地址需要 https");
		if (this.host.state.catalogs.some((c) => c.url === u.href)) throw bad("这个目录已添加", 409);
		this.host.state.catalogs.push({ url: u.href, added_at: Date.now() });
		await this.host.save();
		return this.host.state.catalogs;
	}

	async removeCatalog(url) {
		this.host.state.catalogs = this.host.state.catalogs.filter((c) => c.url !== url);
		await this.host.save();
		return this.host.state.catalogs;
	}

	async setAllowThirdParty(on) {
		this.host.state.allow_third_party = on === true;
		await this.host.save();
	}

	/** Fetches a source into a staging directory and validates it; nothing is installed yet. */
	async preview(source) {
		source = String(source ?? "").trim();
		const official = source.startsWith("bundled:");
		const listed = /^index:([a-z][a-z0-9-]{1,31})@(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)$/.exec(source);
		if (source.startsWith("index:") && !listed) throw bad("插件目录来源应为 index:id@版本");
		if (!official && !listed && !this.host.state.allow_third_party) throw bad("第三方插件未开启：设置 → 插件 → 允许第三方插件", 403);
		const token = randomBytes(12).toString("hex");
		const dir = join(this.host.root, "staging", token);
		let community = false, signedFiles;
		await mkdir(dir, { recursive: true });
		try {
			if (official) {
				const rel = source.slice(8);
				if (!ID.test(rel)) throw bad("官方插件不存在", 404);
				await cp(join(this.host.bundledDir, rel), dir, { recursive: true });
			} else if (listed) {
				// The daemon downloads along the user's routes and checks the
				// package against the signed index before handing it over.
				const staged = await this.host.hostDaemon("POST", `/api/plugins/index/${listed[1]}/stage`, { version: listed[2] });
				community = staged.official !== true;
				signedFiles = staged.files;
				try {
					await cp(staged.dir, dir, { recursive: true });
				} finally {
					// Staging cleanup must preserve the original copy result, including any failure.
					await this.host.hostDaemon("DELETE", `/api/plugins/index/staged/${encodeURIComponent(staged.token)}`).catch(() => {});
				}
			} else if (source.startsWith("path:")) {
				const p = source.slice(5);
				if (!isAbsolute(p)) throw bad("本地路径应为绝对路径");
				await cp(p, dir, { recursive: true, filter: (f) => !f.includes(`${join(p, "node_modules")}`) });
			} else if (source.startsWith("npm:")) {
				const spec = source.slice(4);
				if (!/^(@[\w.-]+\/)?[\w.-]+@\d+\.\d+\.\d+$/.test(spec)) throw bad("npm 来源需要固定版本，例如 npm:@scope/name@1.2.3");
				const { stdout } = await execFileP("npm", ["pack", spec, "--pack-destination", dir, "--json", "--ignore-scripts"], { timeout: 120_000 });
				const file = JSON.parse(stdout)[0].filename;
				await execFileP("tar", ["-xzf", join(dir, file), "-C", dir, "--strip-components=1"], { timeout: 60_000 });
				await rm(join(dir, file), { force: true });
			} else if (source.startsWith("git:")) {
				const [url, ref] = source.slice(4).split("#");
				if (!/^https:\/\//.test(url) || !ref) throw bad("git 来源需要 https 地址和固定版本，例如 git:https://github.com/a/b#v1.0.0");
				await execFileP("git", ["clone", "--depth", "1", "--branch", ref, "--", url, dir], { timeout: 120_000 });
				await rm(join(dir, ".git"), { recursive: true, force: true });
			} else {
				throw bad("来源应为 bundled:、index:、path:、npm: 或 git:");
			}
			if (!(await lstat(join(dir, "package.json"))).isFile()) throw bad("插件清单不能是符号链接");
			const manifest = await this.host.readManifest(dir);
			if (listed && (manifest.id !== listed[1] || manifest.version !== listed[2])) {
				throw bad(`插件包是 ${manifest.id}@${manifest.version}，目录登记的是 ${listed[1]}@${listed[2]}`);
			}
			if (!official && (await this.host.isOfficialId(manifest.id))) throw bad(`id ${manifest.id} 属于官方插件`);
			const web = await webIndex(dir, manifest.web);
			const old = this.host.state.plugins[manifest.id];
			checkVersion(manifest, old);
			const files = await packageIndex(dir);
			if (listed) verifyFiles(signedFiles, files);
			const added = old ? missingGrants(manifest, old) : [];
			this.host.staged.set(token, { dir, manifest, source, official, web, files, old, added, at: Date.now() });
			setTimeout(() => this.host.dropStaged(token), 10 * 60_000).unref?.();
			return {
				token,
				official,
				// From the signed index's reviewed community section.
				community,
				source,
				manifest: publicManifest(manifest),
				update: old ? { from: old.version, added_permissions: [...added] } : null,
			};
		} catch (e) {
			await rm(dir, { recursive: true, force: true });
			throw e;
		}
	}

	async isOfficialId(id) {
		return (await this.host.officialCatalog()).some((e) => e.id === id);
	}

	async dropStaged(token) {
		const s = this.host.staged.get(token);
		this.host.staged.delete(token);
		if (s) await rm(s.dir, { recursive: true, force: true });
	}

	/** Installs a previewed package with exactly the permissions shown. */
}
