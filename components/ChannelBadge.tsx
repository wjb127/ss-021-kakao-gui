import { channelMeta, type MessageChannel } from "@/lib/channel";

/** 채널 글자 아이콘 (K·S·T·@·外) */
export default function ChannelBadge({ channel, size = 16 }: { channel: MessageChannel; size?: number }) {
  const meta = channelMeta(channel);
  return (
    <span
      title={meta.title}
      aria-label={meta.title}
      className="inline-grid place-items-center shrink-0 font-extrabold leading-none"
      style={{
        width: size,
        height: size,
        borderRadius: size * 0.28,
        background: meta.bg,
        color: meta.fg,
        fontSize: size * 0.52,
      }}
    >
      {meta.letter}
    </span>
  );
}
