// yb-speech —— 原生插件，没有 Web 实现。
//
// 网页侧通过 window.Capacitor.Plugins.YbSpeech 调用；
// 该对象由 Capacitor 的 native bridge 在运行时自动生成（读原生插件的 @CapacitorPlugin(name="YbSpeech")），
// 所以这里不需要注册任何东西。这个文件只是让 package 的 main 字段可解析。

module.exports = {};
