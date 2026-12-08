window.koottuDeviceVoice = {
  speak(text, language) {
    return new Promise(resolve => {
      const synth = window.speechSynthesis;
      if (!synth) return resolve(false);
      const voice = synth.getVoices().find(v => v.localService && v.lang.toLowerCase().split('-')[0] === language);
      if (!voice) return resolve(false);
      const utterance = new SpeechSynthesisUtterance(text);
      utterance.voice = voice;
      utterance.lang = voice.lang;
      utterance.onend = () => resolve(true);
      utterance.onerror = () => resolve(false);
      synth.speak(utterance);
    });
  },
  stop() { window.speechSynthesis?.cancel(); }
};
window.speechSynthesis?.getVoices();

