package in.koottu.koottu;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Only links issued by Koottu's invite endpoint may select an initial route. */
final class InvitationLink {
    // An invitation is 32 random bytes encoded as unpadded base64url.
    // Older hash-only links normally open on the web, but can also be forwarded here.
    private static final Pattern INVITE = Pattern.compile("/(?:join)?#(/invite/[A-Za-z0-9_-]{43})");

    private InvitationLink() {}

    static String route(String host, String url) {
        String origin = "https://" + host;
        if (url == null || !url.startsWith(origin)) return null;
        Matcher match = INVITE.matcher(url.substring(origin.length()));
        return match.matches() ? match.group(1) : null;
    }
}
