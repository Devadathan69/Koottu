package in.koottu.koottu;

/** Runs under a stock JDK without Android or real invitation data. */
public final class InvitationLinkTest {
    public static void main(String[] args) {
        String host = "group.example";
        String origin = "https://" + host;
        String route = "/invite/" + "_a-".repeat(14) + "1";
        for (String prefix : new String[]{"/join#", "/#"}) {
            if (!route.equals(InvitationLink.route(host, origin + prefix + route))) {
                throw new AssertionError("Valid invitation was dropped");
            }
        }
        String suffix = "/join#" + route;
        for (String url : new String[]{
            null, "", "http://" + host + suffix, origin + ".wrong" + suffix,
            origin + "@other.example" + suffix, origin + ":123" + suffix,
            origin + "/join?next=/leader#" + route, origin + "/join#/settings",
            origin + "/join#/review/x", origin + "/join#/invite/%2F" + route,
            origin + "/join" + route, origin + suffix + "?next=/buyer",
            origin + suffix + "&access_token=example", origin + suffix + "/",
            origin + suffix + "x", origin + suffix.substring(0, suffix.length() - 1)
        }) {
            if (InvitationLink.route(host, url) != null) {
                throw new AssertionError("Unsafe or malformed link forwarded");
            }
        }
    }
}
