import Foundation

/// A one-operation connection keeps credentials out of URLs, HTTP logs, and cookies.
private final class DirectoryConnection: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = DirectoryConnection()
    private static let endpoint: URL = {
        #if COSET_QA
            let port = UInt16(ProcessInfo.processInfo.environment["COSET_TEST_PORT"] ?? "") ?? 0
            return URL(string: "ws://127.0.0.1:\(port)/sync")!
        #else
            return URL(string: "wss://coset.petitnau.com/sync")!
        #endif
    }()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.timeoutIntervalForRequest = 12
        c.timeoutIntervalForResource = 16
        return URLSession(configuration: c, delegate: DirectoryConnection.shared, delegateQueue: nil)
    }()
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
    func call(_ request: JSON) async throws -> JSON {
        let body = try JSONSerialization.data(withJSONObject: request)
        let task = Self.session.webSocketTask(with: Self.endpoint)
        task.maximumMessageSize = 4 * 1024 * 1024
        let timeout = DispatchWorkItem { task.cancel(with: .goingAway, reason: nil) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 16, execute: timeout)
        defer {
            timeout.cancel()
            task.cancel(with: .normalClosure, reason: nil)
        }
        task.resume()
        let reply: JSON
        do {
            try await task.send(.string(String(decoding: body, as: UTF8.self)))
            switch try await task.receive() {
            case .string(let text): reply = try parseJSON(Data(text.utf8))
            case .data(let data): reply = try parseJSON(data)
            @unknown default: throw CosetError("Unexpected server response.")
            }
        } catch {
            throw CosetError("Can’t reach Coset. You can still open projects saved on this Mac.")
        }
        guard reply.flag("ok") else {
            let error = reply.str("error")
            throw CosetError(error.isEmpty ? "The service could not complete this request." : error)
        }
        return reply.obj("result")
    }
}

struct WorkspaceProject: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    let owner: String
    let pending: Bool
    let updated: Int
    let invited: Int
    init(_ v: JSON) {
        id = v.str("id")
        name = v.str("name")
        owner = v.str("owner")
        pending = v.flag("pending")
        updated = v.int("updated")
        invited = v.int("invited")
    }
}
struct Collaborator: Identifiable, Equatable {
    var id: String { username }
    let username: String
    let pending: Bool
    init(_ v: JSON) {
        username = v.str("username")
        pending = v.flag("pending")
    }
}
/// Only the per-project credential crosses the local editor/agent boundary.
/// A project can be fetched on a new Mac without passing credentials in a link.
struct FolderAccess {
    let room: String
    let username: String
    fileprivate let key: Data
    fileprivate let ticket: String
    var request: JSON {
        ["op": "attach", "username": username, "room": room, "key": key.web64, "ticket": ticket]
    }
}

struct DirectoryClient {
    let account: Account
    init(_ account: Account) { self.account = account }

    func request(_ op: String, _ payload: JSON = [:]) async throws -> JSON {
        var request = payload
        request["type"] = "directory"
        request["version"] = 2
        request["op"] = op
        request["username"] = account.username.isEmpty ? account.pendingName : account.username
        request["token"] = account.token
        return try await DirectoryConnection.shared.call(request)
    }
    func register() async throws -> Account {
        guard account.username.isEmpty, !account.pendingKey.isEmpty, Account.valid(account.pendingName) else {
            throw CosetError("Enter an activation key and a username.")
        }
        let publicKey = try account.publicKey
        do {
            let response = try await request("activate", ["key": account.pendingKey, "public": publicKey])
            guard response.str("username") == account.pendingName else {
                throw CosetError("Check your registration.")
            }
        } catch {
            // Recover a lost reply using this Mac's separate account credential.
            // There is no redeemed key record to recheck.
            guard let identity = try? await request("identity"),
                identity.str("username") == account.pendingName, identity.str("public") == publicKey
            else { throw error }
        }
        var result = account
        result.username = account.pendingName
        result.pendingName = ""
        result.pendingKey = ""
        return result
    }
    static func starter(name: String) -> String {
        let replacements: [Character: String] = [
            "#": "\\#", "$": "\\$", "%": "\\%", "&": "\\&", "{": "\\{", "}": "\\}", "_": "\\_",
            "\\": "\\textbackslash{}", "~": "\\textasciitilde{}", "^": "\\textasciicircum{}",
        ]
        let title = name.map { replacements[$0] ?? String($0) }.joined()
        return #"""
            \documentclass[11pt]{article}
            \usepackage{amsmath,amssymb,amsthm,graphicx}
            \newtheorem{proposition}{Proposition}

            \title{\#(title)}
            \author{}
            \date{}

            \begin{document}
            \maketitle

            \section{Cosets of a subgroup}

            Let $H$ be a subgroup of a group $G$. For each $a\in G$,
            the \emph{left coset} of $H$ represented by $a$ is the set
            \[
                aH=\{ah\mid h\in H\}.
            \]
            For example, the cosets of $3\mathbb Z$ in the additive
            group $\mathbb Z$ are the three residue classes modulo $3$.

            \begin{proposition}
            The distinct left cosets of $H$ form a partition of $G$.
            \end{proposition}

            \begin{proof}
            Since $e\in H$, every $a\in G$ lies in $aH$. Suppose
            $x\in aH\cap bH$. Write $x=ah$ with $h\in H$. Then
            $xH=a(hH)=aH$, since multiplication by $h$ permutes $H$.
            Similarly $xH=bH$, and hence $aH=bH$.
            \end{proof}

            \end{document}

            """#
    }
    func create(_ name: String, text: String? = nil) async throws -> (String, JSON) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let seed = try Replica().call([
            "op": "prepareProject", "text": text ?? Self.starter(name: name), "username": account.username,
        ])
        let room = seed.str("room")
        let key = try Data(web64: seed.str("key"), size: 32)
        let envelope = try account.seal(key, room: room, for: account.username, publicKey: account.publicKey)
        // The raw key is deliberately excluded from this explicit allowlist.
        let result = try await request(
            "create",
            [
                "room": room, "name": name, "first": seed.str("first"),
                "ticket": account.ticket(room), "sealed": envelope,
            ])
        return (room, result)
    }
    func access(_ room: String) async throws -> FolderAccess {
        let reply = try await request("open", ["room": room])
        let key = try account.unseal(reply, room: room)
        return FolderAccess(room: room, username: account.username, key: key, ticket: account.ticket(room))
    }
    func people(_ room: String) async throws -> [Collaborator] {
        try await request("open", ["room": room]).array("members").map(Collaborator.init)
    }
    func invite(_ target: String, to room: String) async throws -> [Collaborator] {
        let target = Account.canonical(target)
        guard Account.valid(target) else { throw CosetError("Enter a registered Coset username.") }
        let person = try await request("lookup", ["room": room, "target": target])
        guard person.str("username") == target else { throw CosetError("Check that username.") }
        let access = try await access(room)
        let sealed = try account.seal(access.key, room: room, for: target, publicKey: person.str("public"))
        return try await request(
            "invite", ["room": room, "target": target, "public": person.str("public"), "sealed": sealed]
        )
        .array("members").map(Collaborator.init)
    }
    func remove(_ target: String, from room: String) async throws -> [Collaborator] {
        try await request("remove", ["room": room, "target": target]).array("members").map(Collaborator.init)
    }
    func respond(_ room: String, accept: Bool) async throws -> JSON {
        var payload: JSON = ["room": room]
        if accept { payload["ticket"] = account.ticket(room) }
        return try await request(accept ? "accept" : "decline", payload)
    }
}
