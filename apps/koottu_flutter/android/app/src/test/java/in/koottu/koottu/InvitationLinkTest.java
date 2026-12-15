package in.koottu.koottu;

/** Runs under a stock JDK without Android or real invitation data. */
public final class InvitationLinkTest {
    public static void main(String[] args) {
        String host = "group.example";
        String origin = "https://" + host;
        String route = "/invite/" + "_a-".repeat(14) + "1";
        String[] pilot = {"koottu.devadathan.cv", "koottu-staging.devadathan.cv"};
        for (String prefix : new String[]{"/join#", "/#"}) {
            if (!route.equals(InvitationLink.route(origin + prefix + route, host, host))) {
                throw new AssertionError("Valid invitation was dropped");
            }
            if (InvitationLink.route(origin + prefix + route, pilot) != null) {
                throw new AssertionError("Pilot accepted another deployment");
            }
            for (String domain : pilot) {
                String url = "https://" + domain + prefix + route;
                if (!route.equals(InvitationLink.route(url, pilot)) ||
                        InvitationLink.route(url, host, host) != null ||
                        InvitationLink.route(url.replace(domain, domain + ".wrong"), pilot) != null) {
                    throw new AssertionError("Incorrect pilot host scope");
                }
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
            if (InvitationLink.route(url, host, host) != null) {
                throw new AssertionError("Unsafe or malformed link forwarded");
            }
        }
    }
}
