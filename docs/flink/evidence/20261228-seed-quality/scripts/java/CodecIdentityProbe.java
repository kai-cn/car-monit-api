import com.ruoyi.flink.common.codec.TrailPointBinaryCodec;
import com.ruoyi.flink.common.enumtype.StateType;

import java.util.HexFormat;

/** 实测：codec v2 对 pointUuid 的折叠行为与 state 编码损失。 */
public class CodecIdentityProbe {
    public static void main(String[] args) {
        HexFormat hex = HexFormat.of();
        String[] samples = {
                "730000000000000123",              // FeeRecord 的 big_id（实时链路 pointUuid）
                "E730000000000000124",             // FEE_STATION_ENTER 的 id
                "X730000000000000125",             // FEE_STATION_EXIT 的 id
                "7e84bcca-82e2-4e7c-a38c-de2cb6f3611e" // GantryCapture 的 datauuid
        };
        for (String s : samples) {
            byte[] b = TrailPointBinaryCodec.pointUuid16(s);
            System.out.printf("pointUuid16(%s) = %s%n", s, b == null ? "null" : hex.formatHex(b));
        }
        for (StateType t : StateType.values()) {
            System.out.printf("stateIndex(%s) = %d%n", t.name(), TrailPointBinaryCodec.stateIndex(t));
        }
    }
}
