import Vapor
import LocomoSwift

// configures your application
public func configure(_ app: Application) async throws {
    // uncomment to serve files from /Public folder
    // app.middleware.use(FileMiddleware(publicDirectory: app.directory.publicDirectory))

    // Initialize shared services (singletons)
    let feedManager = FeedManager(logger: app.logger)
    let realtimeManager = RealtimeManager()
    let registry = DataSourceRegistry.configured(logger: app.logger)

    try routes(app, feedManager: feedManager, realtimeManager: realtimeManager, registry: registry)
}
