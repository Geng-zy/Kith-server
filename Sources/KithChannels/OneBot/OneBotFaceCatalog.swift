// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Adapter-private QQ/OneBot system face catalog (`internal` to `KithChannels/OneBot`).
/// Never leaks single-platform face IDs or concepts into `KithContracts` or core orchestration.
enum OneBotFaceCatalog: Sendable {
    private static let compactEntries: [String] = [
        "0:惊讶,1:撇嘴,2:色,3:发呆,4:得意,5:流泪,6:害羞,7:闭嘴,8:睡,9:大哭,10:尴尬,11:发怒,12:调皮",
        "13:呲牙,14:微笑,15:难过,16:酷,18:抓狂,19:吐,20:偷笑,21:可爱,22:白眼,23:傲慢,24:饥饿,25:困",
        "26:惊恐,27:流汗,28:憨笑,29:悠闲,30:奋斗,31:咒骂,32:疑问,33:嘘,34:晕,35:折磨,36:衰,37:骷髅",
        "38:敲打,39:再见,41:发抖,42:爱情,43:跳跳,46:猪头,49:拥抱,53:蛋糕,54:闪电,55:炸弹,56:刀,57:足球",
        "59:便便,60:咖啡,61:饭,63:玫瑰,64:凋谢,66:爱心,67:心碎,69:礼物,72:围观,74:太阳,75:月亮,76:赞",
        "77:踩,78:握手,79:胜利,85:飞吻,86:怄火,89:西瓜,96:冷汗,97:擦汗,98:抠鼻,99:鼓掌,100:糗大了",
        "101:坏笑,102:左哼哼,103:右哼哼,104:哈欠,105:鄙视,106:委屈,107:快哭了,108:阴险,109:亲亲",
        "110:吓,111:可怜,112:菜刀,113:啤酒,114:篮球,115:乒乓,116:示爱,117:瓢虫,118:抱拳,119:勾引",
        "120:拳头,121:差劲,122:爱你,123:NO,124:OK,125:转圈,126:磕头,127:回头,128:跳绳,129:挥手",
        "130:激动,131:街舞,132:献吻,133:左太极,134:右太极,136:双喜,137:鞭炮,138:灯笼,140:K歌,144:喝彩",
        "145:祈祷,146:爆筋,147:棒棒糖,148:喝奶,151:飞机,158:钞票,168:药,169:手枪,171:茶,172:眨眼睛",
        "173:泪奔,174:无奈,175:卖萌,176:小纠结,177:喷血,178:斜眼笑,179:doge,180:惊喜,181:骚扰",
        "182:笑哭,183:我最美,184:河蟹,185:羊驼,187:幽灵,188:蛋,190:菊花,192:红包,193:大笑,194:不开心",
        "197:冷漠,198:呃,199:好棒,200:拜托,201:点赞,202:无聊,203:托脸,204:吃,205:送花,206:害怕",
        "207:花痴,208:小样儿,210:飙泪,211:我不看,212:托腮,214:啵啵,215:糊脸,216:拍头,217:扯一扯",
        "218:舔一舔,219:蹭一蹭,220:拽炸天,221:顶呱呱,222:抱抱,223:暴击,224:开枪,225:撩一撩,226:拍桌",
        "227:拍手,228:恭喜,229:干杯,230:嘲讽,231:哼,232:佛系,233:掐一掐,234:惊呆,235:颤抖,236:啃头",
        "237:偷看,238:扇脸,239:原谅,240:喷脸,241:生日快乐,242:头撞击,243:甩头,244:扔狗,245:加油必胜",
        "246:加油抱抱,247:口罩护体,260:搬砖中,261:忙到飞起,262:脑阔疼,263:沧桑,264:捂脸,265:辣眼睛",
        "266:哦哟,267:头秃,268:问号脸,269:暗中观察,270:emm,271:吃瓜,272:呵呵哒,273:我酸了,274:太南了",
        "276:辣椒酱,277:汪汪,278:汗,279:打脸,280:击掌,281:无眼笑,282:敬礼,283:狂笑,284:面无表情",
        "285:摸鱼,286:魔鬼笑,287:哦,288:请,289:睁眼,290:敲开心,291:震惊,292:让我康康,293:摸锦鲤",
        "294:期待,295:拿到红包,296:真好,297:拜谢,298:元宝,299:牛啊,300:胖三斤,301:好闪,302:左拜年",
        "303:右拜年,304:红包包,305:右亲亲,306:牛气冲天,307:喵喵,308:求红包,309:谢红包,310:新年烟花",
        "311:打call,312:变形,314:仔细分析,315:加油,316:我没事,317:菜汪,318:崇拜,319:比心,320:庆祝",
        "322:拒绝,323:嫌弃,324:吃糖,325:惊吓,326:生气,332:举牌牌,333:烟花,334:虎虎生威,336:豹富",
        "337:花朵脸,338:我想开了,339:舔屏,341:打招呼,342:酸Q,343:我方了,344:大怨种,345:红包多多",
        "346:你真棒棒,347:大展宏兔,349:坚强,350:贴贴,351:敲敲,352:咦,353:拜托了,354:尊嘟假嘟",
        "355:耶,356:666,357:裂开,358:大拇指,359:比耶,360:心心眼,361:躺平,362:摸摸头,363:加油鸭",
        "364:干饭,365:喝奶茶,366:好耶,367:震惊到模糊,368:乖巧,369:得意笑,370:小丑,371:哭唧唧",
        "372:抱大腿,373:溜了,374:冲鸭,375:真香,376:社死,377:绝绝子,378:破防了,379:贴贴猫,380:点赞猫",
        "381:开心猫,382:委屈猫,383:比心猫,384:晚安,385:早安,386:收到,387:辛苦了,388:谢谢老板",
        "389:哈哈哈哈,390:笑死,391:确实,392:离谱,393:懂了,394:疑惑,395:无语,396:抱抱你,397:贴心",
        "398:加油呀,399:比个心",
    ]

    private static let table: [Int: String] = {
        var result: [Int: String] = [:]
        result.reserveCapacity(300)
        for line in compactEntries {
            for pair in line.split(separator: ",") {
                let parts = pair.split(separator: ":", maxSplits: 1)
                if parts.count == 2, let key = Int(parts[0]) {
                    result[key] = String(parts[1])
                }
            }
        }
        return result
    }()

    /// Renders a system face segment into bracketed text, preferring a valid protocol summary,
    /// falling back to the adapter-private catalog, and gracefully degrading to `[表情]`.
    static func render(id: String, fallbackSummary: String? = nil) -> String {
        if let cleaned = cleanSummary(fallbackSummary) {
            return "[\(cleaned)]"
        }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let numericID = Int(trimmedID), let label = table[numericID] {
            return "[\(label)]"
        }
        return "[表情]"
    }

    private static func cleanSummary(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let scalars = raw.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F
        }
        var trimmed = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("[") {
            trimmed.removeFirst()
        }
        while trimmed.hasSuffix("]") {
            trimmed.removeLast()
        }
        if trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
