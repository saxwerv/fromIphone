import { speechRecognizer } from '@kit.CoreSpeechKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

/**
 * 端侧语音识别（Core Speech Kit）。把中文语音转成文字，再交给 VoiceScheduleParser 解析成日程字段。
 *
 * 调用链：requestPermission → createEngine → setListener → startListening → 说话 → onResult → stop/finish → shutdown。
 * 识别不支持模拟器，需真机；首次会弹麦克风权限。
 *
 * 回调通过构造函数传入的 onText / onStatus 把结果和状态吐给页面，页面不感知引擎细节。
 */
export class AsrManager {
  private engine: speechRecognizer.SpeechRecognitionEngine | undefined = undefined;
  private sessionId: string = '';
  private listening: boolean = false;
  /** 最近一次识别回调的原始信息，用于排查"结果为空"。 */
  private lastResultInfo: string = '';

  /** 识别到文字时回调（可能是中间结果，isLast=true 为最终结果）。 */
  onText: (text: string, isLast: boolean) => void = () => {};
  /** 状态/错误变化时回调，供页面显示。 */
  onStatus: (text: string) => void = () => {};
  /** 诊断回调：每次 onResult 的原始信息，即使文字为空也会触发。 */
  onDebug: (text: string) => void = () => {};

  /** 动态申请麦克风权限。返回是否已授权。 */
  async requestPermission(context: common.UIAbilityContext): Promise<boolean> {
    const atManager = abilityAccessCtrl.createAtManager();
    const perms: Permissions[] = ['ohos.permission.MICROPHONE'];
    try {
      const res = await atManager.requestPermissionsFromUser(context, perms);
      const granted: boolean = res.authResults.length > 0 &&
        res.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
      if (!granted) {
        this.onStatus('未授权麦克风权限，请在 设置 → 应用 里允许');
      }
      return granted;
    } catch (e) {
      this.onStatus('申请麦克风权限失败：' + this.errText(e));
      return false;
    }
  }

  /** 把异常转成可读文本：BusinessError 直接 String 会得到 [Object Object]。 */
  private errText(e: Object): string {
    const err = e as BusinessError;
    if (err && typeof err.code === 'number' && typeof err.message === 'string') {
      return '[' + err.code + '] ' + err.message;
    }
    return String(e);
  }

  /** 给引擎安装识别回调。 */
  private installListener(engine: speechRecognizer.SpeechRecognitionEngine): void {
    const listener: speechRecognizer.RecognitionListener = {
      onStart: (sessionId: string, eventMessage: string): void => {
        this.onDebug('onStart');
        this.onStatus('已开始聆听');
      },
      onEvent: (sessionId: string, eventCode: number, eventMessage: string): void => {
        // eventCode 1=开始采集音频，3=音频结束
        this.onDebug('onEvent(' + eventCode + ')');
      },
      onResult: (sessionId: string, result: speechRecognizer.SpeechRecognitionResult): void => {
        const text: string = result.result;
        // 无论文字是否为空都上报，方便定位"结果为空"是没回调还是没识别到
        this.onDebug('onResult len=' + text.length + ' final=' + result.isFinal +
          ' last=' + result.isLast + ' [' + text + ']');
        if (text.length > 0) {
          // 结果通常是整句覆盖式回调，取最新一次（最终结果最长）
          this.onText(text, result.isLast || result.isFinal);
        }
      },
      onComplete: (sessionId: string, eventMessage: string): void => {
        this.listening = false;
        this.onDebug('onComplete');
        this.onStatus('识别结束');
      },
      onError: (sessionId: string, errorCode: number, errorMessage: string): void => {
        this.listening = false;
        this.onDebug('onError(' + errorCode + ')');
        this.onStatus('识别出错（' + errorCode + '）：' + errorMessage);
      },
    };
    engine.setListener(listener);
  }

  /**
   * 创建引擎（只创建一次，复用）。
   * 逐个配置尝试：多数华为机型预置离线引擎（online=1）且无需 AGC 开通，
   * 先离线后在线，并各试一次不带 extraParams 的最简配置，兼容不同系统版本。
   */
  private async ensureEngine(): Promise<boolean> {
    if (this.engine) {
      return true;
    }
    const extraParam: Record<string, Object> = {
      'locate': 'CN',
      'recognizerMode': 'short',
    };
    const configs: speechRecognizer.CreateEngineParams[] = [
      { language: 'zh-CN', online: 1, extraParams: extraParam },
      { language: 'zh-CN', online: 0, extraParams: extraParam },
      { language: 'zh-CN', online: 1 },
      { language: 'zh-CN', online: 0 },
    ];
    let lastErr: string = '';
    for (const cfg of configs) {
      try {
        this.engine = await speechRecognizer.createEngine(cfg);
        this.installListener(this.engine);
        return true;
      } catch (e) {
        lastErr = this.errText(e);
        this.engine = undefined;
      }
    }
    this.onStatus('创建语音引擎失败：' + lastErr);
    return false;
  }

  /** 开始聆听。调用前需先 requestPermission。 */
  async start(): Promise<boolean> {
    const ok = await this.ensureEngine();
    if (!ok || !this.engine) {
      return false;
    }
    this.sessionId = 'asr_' + Date.now();
    const audioInfo: speechRecognizer.AudioInfo = {
      audioType: 'pcm',
      sampleRate: 16000,
      soundChannel: 1,
      sampleBit: 16,
    };
    // recognitionMode 必须显式设为 0 = 从麦克风实时录音识别。
    // 不传时默认为 1（writeAudio 喂音频流），引擎拿不到任何声音，onResult 结果为空。
    const startExtra: Record<string, Object> = {
      'recognitionMode': 0,
      'vadBegin': 2000,
      'vadEnd': 3000,
      'maxAudioDuration': 60000,
    };
    const startParams: speechRecognizer.StartParams = {
      sessionId: this.sessionId,
      audioInfo: audioInfo,
      extraParams: startExtra,
    };
    try {
      this.engine.startListening(startParams);
      this.listening = true;
      this.onStatus('正在聆听，说完点“停止并解析”');
      return true;
    } catch (e) {
      this.onStatus('启动识别失败：' + this.errText(e));
      this.listening = false;
      return false;
    }
  }

  /** 停止聆听并让引擎收尾（最终结果会在 onResult 里以 isLast=true 回调）。 */
  stop(): void {
    if (!this.engine || !this.listening) {
      return;
    }
    try {
      this.engine.finish(this.sessionId);
      this.listening = false;
    } catch (e) {
      this.onStatus('结束识别失败：' + this.errText(e));
    }
  }

  /** 页面销毁时调用：结束当前会话并释放引用。 */
  release(): void {
    if (this.engine) {
      try {
        if (this.listening) {
          this.engine.cancel(this.sessionId);
        }
        this.engine.shutdown();
      } catch (e) {
        // 释放失败不影响页面退出
      }
    }
    this.engine = undefined;
    this.listening = false;
  }

  isListening(): boolean {
    return this.listening;
  }
}
