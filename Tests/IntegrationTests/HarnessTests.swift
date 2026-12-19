import Testing

@Suite(.enabled(if: TestServers.available)) struct HarnessTests {
    @Test func containersAnswer() {
        #expect(TestServers.available, "run: docker compose -f docker/compose.yml up -d")
        #expect(TestServers.canConnect(TestServers.sshPort))
    }
}
