package in.koottu.koottu;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Only links issued by Koottu's invite endpoint may select an initial route. */
final class InvitationLink {
    // An invitation is 32 random bytes encoded as unpadded base64url.
    // Older hash-only links normally open on the web, but can also be forwarded here.
    private static final Pattern INVITE = Pattern.compile("/(?:join)?#(/invite/[A-Za-z0-9_-]{43})");

    private InvitationLink() {}

    static String route(String url, String... hosts) {
        if (url == null) return null;
        for (String host : hosts) {
            String origin = "https://" + host;
            if (!url.startsWith(origin + "/")) continue;
            Matcher match = INVITE.matcher(url.substring(origin.length()));
            return match.matches() ? match.group(1) : null;
        }
        return null;
    }
}
