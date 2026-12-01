#!/usr/bin/perl
# Makes FFmpeg's native AAC encoder constant-bitrate (CBR) when -b:a is set:
# every frame is padded with AAC fill elements (ID_FIL / EXT_FILL) so the running
# total of bytes always equals bitrate * time; overshoot is drained via the rate target.
# The psy model still sees the unpadded size, so coding decisions are unchanged.
# Usage: perl tools/aac-cbr.pl <ffmpeg-source-dir>
use strict;
use warnings;

my $dir = shift or die "usage: aac-cbr.pl <ffmpeg-source-dir>\n";

sub edit {
    my ($file, $old, $new) = @_;
    local $/;
    open my $in, '<', $file or die "$file: $!";
    my $s = <$in>;
    close $in;
    my $i = index($s, $old);
    die "aac-cbr: anchor not found in $file:\n$old\n" if $i < 0;
    substr($s, $i, length $old) = $new;
    open my $out, '>', $file or die "$file: $!";
    binmode $out;
    print $out $s;
    close $out;
}

my $h = "$dir/libavcodec/aacenc.h";
my $c = "$dir/libavcodec/aacenc.c";

edit($h, <<'OLD', <<'NEW');
    int last_frame_pb_count;                     ///< number of bits for the previous frame
OLD
    int last_frame_pb_count;                     ///< number of bits for the previous frame
    int64_t cbr_frames;                          ///< IVI MUX CBR: frames written
    int64_t cbr_bytes;                           ///< IVI MUX CBR: bytes written (incl. fill)
NEW

edit($c, <<'OLD', <<'NEW');
        rate_bits = FFMIN(rate_bits, 6144 * s->channels - 3);
        too_many_bits = FFMAX(target_bits, rate_bits);
OLD
        rate_bits = FFMIN(rate_bits, 6144 * s->channels - 3);
        {   /* IVI MUX CBR: aim lower while we are ahead of the constant-rate budget */
            int64_t excess = s->cbr_bytes * 8 -
                             s->cbr_frames * avctx->bit_rate * 1024 / avctx->sample_rate;
            if (excess > 0)
                rate_bits = FFMAX(rate_bits / 2, rate_bits - (int)FFMIN(excess / 4, rate_bits));
        }
        too_many_bits = FFMAX(target_bits, rate_bits);
NEW

edit($c, <<'OLD', <<'NEW');
    put_bits(&s->pb, 3, TYPE_END);
    flush_put_bits(&s->pb);

    s->last_frame_pb_count = put_bits_count(&s->pb);
    avpkt->size            = put_bytes_output(&s->pb);
OLD
    {   /* IVI MUX CBR: pad the frame up to the constant-rate budget */
        int content_bits = put_bits_count(&s->pb);
        if (!(avctx->flags & AV_CODEC_FLAG_QSCALE)) {
            int64_t rate8 = 8LL * avctx->sample_rate;
            int64_t total = ((s->cbr_frames + 1) * avctx->bit_rate * 1024 + rate8 - 1) / rate8;
            int64_t want  = FFMIN(total - s->cbr_bytes, 6144 * s->channels / 8);
            int avail = (int)(want * 8) - content_bits - 3;
            while (avail >= 7) {
                int cnt = avail >= 2167 ? 269
                        : avail >= 135  ? (avail - 15) / 8
                        : FFMIN(14, (avail - 7) / 8);
                put_bits(&s->pb, 3, TYPE_FIL);
                put_bits(&s->pb, 4, FFMIN(cnt, 15));
                if (cnt >= 15)
                    put_bits(&s->pb, 8, cnt - 14);
                if (cnt > 0) {
                    put_bits(&s->pb, 8, 0); /* extension_type EXT_FILL + fill_nibble */
                    for (i = 1; i < cnt; i++)
                        put_bits(&s->pb, 8, 0xA5);
                }
                avail -= 7 + (cnt >= 15 ? 8 : 0) + 8 * cnt;
            }
        }
        put_bits(&s->pb, 3, TYPE_END);
        flush_put_bits(&s->pb);
        s->last_frame_pb_count = (content_bits + 3 + 7) & ~7;
    }
    avpkt->size            = put_bytes_output(&s->pb);
    s->cbr_frames++;
    s->cbr_bytes += avpkt->size;
NEW

print "aac-cbr: patched $c\n";
