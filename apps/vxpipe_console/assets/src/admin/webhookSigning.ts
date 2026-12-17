export type SigningKeys = { public_keys: string[]; version: number };
export type SigningAction = "rotate" | "retire-previous";

export function signingKeys(data: unknown): SigningKeys {
  if (!data || typeof data !== "object" || !("version" in data) || !("public_keys" in data)) throw new Error();
  const { public_keys, version } = data;
  if (typeof version !== "number" || !Number.isSafeInteger(version) || version < 1 ||
      !Array.isArray(public_keys) || public_keys.length < 1 || public_keys.length > 2 ||
      !public_keys.every(key => typeof key === "string" && /^whpk_[a-zA-Z0-9+/]{43}=$/.test(key))) throw new Error();
  return { version, public_keys };
}
