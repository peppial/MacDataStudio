import CMariaDB

public enum DBClient {
    public static func clientVersion() -> String { String(cString: mysql_get_client_info()) }
}
