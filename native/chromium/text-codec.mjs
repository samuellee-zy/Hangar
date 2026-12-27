// JavaScriptCore provides ECMAScript, while Ghostery also uses the web UTF-8 codecs.
import { TextDecoder, TextEncoder } from '@exodus/bytes/encoding-lite.js';
globalThis.TextDecoder ??= TextDecoder;
globalThis.TextEncoder ??= TextEncoder;
