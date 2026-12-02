import Foundation

/// RVC 翻唱应用的常用音色（来自应用内置音色列表）。
/// 用户训练好自己的音色模型后，可在 SingingView 里选「自定义音色」填完整 .pth 路径。
enum SingingVoices {
    /// 展示名 -> 应用接受的音色值（.pth 路径）
    static let all: [(label: String, value: String)] = [
        ("默认", "default/default.pth"),
        ("少萝(自练)", "罕见少萝(自练)/kekev2_e300.pth"),
        ("群美", "jiu/qunmei.pth"),
        ("初雪", "chuxuexue/chuxuexue.pth"),
        ("初雪V2", "chuxuenew/chuxuenew.pth"),
        ("可软", "keruan/keruan.pth"),
        ("可软V2", "keruanv2/keruanv2.pth"),
        ("暖阳", "lanyangyang/lanyangyang.pth"),
        ("灵音", "lingyin/lins.pth"),
        ("男声", "nanshen/ddly.pth"),
        ("纳西妲", "naxida/Nahida.pth"),
        ("少女音", "shaonvyin/shaonvyin.pth"),
        ("少萝奇奇", "shaoluoqiqiplus/shaoluoqiqiplus.pth"),
        ("温柔女声", "wenrouyujie/wenrou.pth"),
        ("芯乖V1", "xinguaiV1/xinguaiV1.pth"),
        ("芯乖V2", "xinguaiV2/xinguaiV2.pth"),
        ("新海", "xinhai/xinhai_e500.pth"),
        ("雪糕", "xuegao/xuegao.pth"),
        ("叶子", "yezi/yezi.pth"),
        ("御姐", "zhenxun/yuejie.pth"),
        ("周洁", "zhoushuyi/zhoujie.pth"),
        ("周周", "zhouzhou/zhouzhou.pth"),
        ("青雀", "极品少女/青雀.pth"),
        ("三月七", "纯真少女三月/三月七.pth"),
        ("肖敏", "XiaoM48/XiaoM48.pth"),
        ("少宇", "Shaoyu/Shaoyu.pth"),
        ("电台", "diantai/diantai.pth"),
        ("建模", "jianmo/ayjm1_e240.pth"),
        ("小菊", "xiaojuDLC/xiaojuDLC.pth"),
        ("Yves", "yves/yves.pth"),
        ("伞兵", "bachong/BACHONGSHENZI1.pth"),
        ("九曲", "jiuyue/jiuyue.pth")
    ]
}
