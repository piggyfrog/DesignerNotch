(() => {
  if (globalThis.designerNotchPortRequest) return;

  globalThis.designerNotchPortRequest = (port, disconnectMessage) => {
    let pending = null;
    let disconnected = false;
    port.onMessage.addListener(reply => {
      if (!pending) return;
      const { resolve, reject, timer } = pending;
      pending = null;
      clearTimeout(timer);
      if (reply?.ok) resolve(reply);
      else reject(new Error(reply?.error || "收藏失败。"));
    });
    port.onDisconnect.addListener(() => {
      void chrome.runtime.lastError;
      disconnected = true;
      if (!pending) return;
      const { reject, timer } = pending;
      pending = null;
      clearTimeout(timer);
      reject(new Error(disconnectMessage));
    });

    return message => new Promise((resolve, reject) => {
      if (pending || disconnected) {
        reject(new Error(disconnectMessage));
        return;
      }
      const timer = setTimeout(() => {
        pending = null;
        port.disconnect();
        reject(new Error("未收到保存结果，请先检查灵感库。"));
      }, 125000);
      pending = { resolve, reject, timer };
      try {
        port.postMessage(message);
      } catch {
        clearTimeout(timer);
        pending = null;
        reject(new Error(disconnectMessage));
      }
    });
  };
})();
