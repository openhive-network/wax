/**
 * Replaces every `"timestamp":"..."` of an fc exception JSON with a fixed placeholder, so errors thrown in different seconds compare equal.
 *
 * Self-contained, so it can be passed as an argument to `waxTest`/`wasmTest` and evaluated in the web environment.
 */
export const withoutFcTimestamps = (message: string): string => message.replace(/"timestamp":"[^"]*"/g, '"timestamp":"<timestamp>"');
