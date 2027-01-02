// The account choice survives credential expiry and logout. Runtime API keys
// otherwise take precedence over stored OAuth in the SDK.
export function bindAccess(runtime, method, checkOrigin) {
	if (!["oauth", "api_key", "signed_out"].includes(method)) throw new Error("Invalid access method");
	const resolve = runtime.getAuth.bind(runtime);
	const available = runtime.getAvailable.bind(runtime);
	const reconnect = () => Object.assign(new Error("请重新连接 ChatGPT 账号。不会自动改用 API Key。"), { status: 401 });
	const usable = () =>
		method === "oauth" ? runtime.isUsingOAuth("openai") : method === "api_key" && !runtime.isUsingOAuth("openai");
	runtime.getAvailable = async (...args) =>
		(await available(...args)).filter((m) => m.provider !== "openai" || usable());
	runtime.getAuth = async (model, options) => {
		if (typeof model !== "string") checkOrigin?.(model);
		if ((model?.provider ?? model) !== "openai") return resolve(model, options);
		if (!usable() || (method === "oauth" && options?.apiKey)) throw reconnect();
		const result = await resolve(model, options);
		if ((result?.source === "OAuth") !== (method === "oauth")) throw reconnect();
		return result;
	};
}
