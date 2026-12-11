import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { bundleManager } from '@kit.AbilityKit';
import { buffer, util } from '@kit.ArkTS';
import { NW_REQ_SECRET, NW_SERVER_PUB_PEM } from './ApiAuthSecret.local';
import { Logger } from '../../common/Logger';

const MAX_SKEW_MS: number = 5 * 60 * 1000;

/**
 * 前后端双向鉴权与防篡改：
 * 1. 上行（客户端 → 服务端）：HMAC-SHA256(method + pathAndQuery + ts + nonce) 防参数篡改与重放
 * 2. 下行（服务端 → 客户端）：ECDSA P-256 (ECC256|SHA256) 非对称验签，公钥公开也不怕伪造，防中间人篡改响应
 */
export class ApiAuth {
  private static symKey: cryptoFramework.SymKey | null = null;
  private static pubKey: cryptoFramework.PubKey | null = null;
  private static b64: util.Base64Helper = new util.Base64Helper();
  private static cachedUa: string = '';

  /** 极简无指纹 User-Agent（仅应用名、版本号与平台，不含机型/系统细分版本/任何设备标识） */
  static userAgent(): string {
    if (ApiAuth.cachedUa.length > 0) return ApiAuth.cachedUa;
    let ver: string = '1.0.1';
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info.versionName && info.versionName.length > 0) {
        ver = info.versionName;
      }
    } catch (e) {
      // 兜底使用默认版本号
    }
    ApiAuth.cachedUa = 'NightWindow/' + ver + ' (HarmonyOS)';
    return ApiAuth.cachedUa;
  }

  private static utf8Bytes(text: string): Uint8Array {
    return new Uint8Array(buffer.from(text, 'utf-8').buffer);
  }

  private static bytesToHex(bytes: Uint8Array): string {
    const hex: string = '0123456789abcdef';
    let out: string = '';
    for (let i = 0; i < bytes.length; i++) {
      const b: number = bytes[i];
      out += hex.charAt((b >> 4) & 0x0F) + hex.charAt(b & 0x0F);
    }
    return out;
  }

  private static getSymKey(): cryptoFramework.SymKey | null {
    if (NW_REQ_SECRET.length === 0) return null;
    if (ApiAuth.symKey !== null) return ApiAuth.symKey;
    const gen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('HMAC');
    ApiAuth.symKey = gen.convertKeySync({ data: ApiAuth.utf8Bytes(NW_REQ_SECRET) });
    return ApiAuth.symKey;
  }

  private static getPubKey(): cryptoFramework.PubKey | null {
    if (NW_SERVER_PUB_PEM.length === 0) return null;
    if (ApiAuth.pubKey !== null) return ApiAuth.pubKey;
    const gen: cryptoFramework.AsyKeyGenerator = cryptoFramework.createAsyKeyGenerator('ECC256');
    const kp: cryptoFramework.KeyPair = gen.convertPemKeySync(NW_SERVER_PUB_PEM, null);
    ApiAuth.pubKey = kp.pubKey;
    return ApiAuth.pubKey;
  }

  /** 生成带防篡改/防重放签名的请求头 */
  static buildHeaders(method: string, pathAndQuery: string): Record<string, string> {
    const headers: Record<string, string> = {
      'Accept-Encoding': 'identity',
      'User-Agent': ApiAuth.userAgent()
    };
    try {
      const key: cryptoFramework.SymKey | null = ApiAuth.getSymKey();
      if (key === null) return headers;

      const ts: string = Date.now().toString();
      const rand: cryptoFramework.Random = cryptoFramework.createRandom();
      const nonce: string = ApiAuth.bytesToHex(rand.generateRandomSync(16).data);
      const payload: string = method.toUpperCase() + '\n' + pathAndQuery + '\n' + ts + '\n' + nonce;

      const mac: cryptoFramework.Mac = cryptoFramework.createMac('SHA256');
      mac.initSync(key);
      mac.updateSync({ data: ApiAuth.utf8Bytes(payload) });
      const sigHex: string = ApiAuth.bytesToHex(mac.doFinalSync().data);

      headers['X-NW-Ts'] = ts;
      headers['X-NW-Nonce'] = nonce;
      headers['X-NW-Req-Sig'] = sigHex;
    } catch (e) {
      const err = e as Error;
      Logger.error('api auth sign fail: ' + err.message);
    }
    return headers;
  }

  private static readHeader(headerObj: Object | undefined, lowerName: string): string {
    if (headerObj === undefined || headerObj === null) return '';
    const map: Record<string, Object> = headerObj as Record<string, Object>;
    const keys: string[] = Object.keys(map);
    for (const k of keys) {
      if (k.toLowerCase() === lowerName) {
        const v: Object = map[k];
        if (typeof v === 'string') return v;
        if (Array.isArray(v) && v.length > 0) return String(v[0]);
        return String(v);
      }
    }
    return '';
  }

  /** 校验服务端 ECDSA P-256 响应签名与时间戳新鲜度；任一失败直接拒收防篡改 */
  static verifyResponse(headerObj: Object | undefined, rawBody: string): boolean {
    if (NW_SERVER_PUB_PEM.length === 0) return true;
    try {
      const pub: cryptoFramework.PubKey | null = ApiAuth.getPubKey();
      if (pub === null) return false;

      const tsRaw: string = ApiAuth.readHeader(headerObj, 'x-nw-res-ts').trim();
      const sigB64: string = ApiAuth.readHeader(headerObj, 'x-nw-res-sig').trim();
      if (tsRaw.length === 0 || sigB64.length === 0) {
        Logger.error('api res sig missing');
        return false;
      }

      const ts: number = Number(tsRaw);
      if (!Number.isFinite(ts) || Math.abs(Date.now() - ts) > MAX_SKEW_MS) {
        Logger.error('api res ts expired: ' + tsRaw);
        return false;
      }

      const sigBytes: Uint8Array = ApiAuth.b64.decodeSync(sigB64);
      const verifier: cryptoFramework.Verify = cryptoFramework.createVerify('ECC256|SHA256');
      verifier.initSync(pub);
      const ok: boolean = verifier.verifySync(
        { data: ApiAuth.utf8Bytes(tsRaw + '\n' + rawBody) },
        { data: sigBytes }
      );
      if (!ok) {
        Logger.error('api res sig mismatch (tampered)');
      }
      return ok;
    } catch (e) {
      const err = e as Error;
      Logger.error('api res verify error: ' + err.message);
      return false;
    }
  }
}
