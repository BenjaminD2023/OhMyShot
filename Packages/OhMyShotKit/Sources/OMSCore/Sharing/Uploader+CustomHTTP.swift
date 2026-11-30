import Foundation
import OSLog

extension Uploader {
    func uploadWithCustomHTTP(
        _ fileURL: URL,
        name: String,
        destination: UploadDestination,
        settings: CustomHTTPSettings,
        transport: Transport, isProbe: Bool
    ) async throws -> UploadResult {
        let context = ShareXTemplate.Context(fileName: name)
        var prepared = try customRequest(settings, destination: destination, context: context, isProbe: isProbe)
        let temporary = try await prepareBody(for: &prepared, file: fileURL, settings: settings, destination: destination, context: context)
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        let response = try await transport.send(prepared.request, body: temporary ?? fileURL)
        return try Self.customResult(response, settings: settings, name: name, requestValues: prepared.values)
    }

    private struct CustomRequest {
        var request: URLRequest
        var values: Set<String>
    }

    private func customRequest(
        _ settings: CustomHTTPSettings, destination: UploadDestination, context: ShareXTemplate.Context, isProbe: Bool
    ) throws -> CustomRequest {
        let url = try customRequestURL(settings, destination: destination, context: context)
        var values = Set(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.compactMap(\.value) ?? [])
        var request = URLRequest(url: url)
        request.httpMethod = settings.method.rawValue
        for header in settings.headerNames {
            let value = try Self.evaluateRequest(secret(SecretField.header(header), of: destination), in: context)
            request.setValue(value, forHTTPHeaderField: header)
            values.insert(value)
            if header.caseInsensitiveCompare("Authorization") == .orderedSame, let space = value.firstIndex(of: " ") {
                values.insert(String(value[value.index(after: space)...]))
            }
        }
        if isProbe { request.setValue("*", forHTTPHeaderField: "If-None-Match") }
        return CustomRequest(request: request, values: values)
    }

    private func customRequestURL(
        _ settings: CustomHTTPSettings, destination: UploadDestination, context: ShareXTemplate.Context
    ) throws -> URL {
        // The address with its file name encoded, then the query parameters after it.
        let address = try Self.evaluateRequest(settings.requestURL, in: .init(fileName: context.fileName, encodesFileName: true))
        var text = address.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "https://" + text }
        let query = try settings.parameterNames.map { parameter in
            let value = try Self.evaluateRequest(secret(SecretField.parameter(parameter), of: destination), in: context)
            return "\(SigV4Signer.encode(parameter))=\(SigV4Signer.encode(value))"
        }
        if !query.isEmpty { text += (text.contains("?") ? "&" : "?") + query.joined(separator: "&") }
        guard let url = UploadAddress.http(text), url.fragment == nil else {
            throw UploadError.invalidConfiguration(String(localized: "the request URL isn’t an http or https address", bundle: .module))
        }
        return url
    }

    private static func evaluateRequest(_ source: String, in context: ShareXTemplate.Context) throws -> String {
        do { return try ShareXTemplate(source, scope: .request).evaluate(context) }
        catch let error as ShareXTemplateError { throw UploadError.invalidConfiguration(error.localizedDescription) }
    }

    private func prepareBody(
        for prepared: inout CustomRequest, file: URL, settings: CustomHTTPSettings,
        destination: UploadDestination, context: ShareXTemplate.Context
    ) async throws -> URL? {
        switch settings.bodyType {
        case .binary:
            if prepared.request.value(forHTTPHeaderField: "Content-Type") == nil {
                prepared.request.setValue(Self.mimeType(of: file), forHTTPHeaderField: "Content-Type")
            }
            return nil
        case .multipartFormData:
            guard !settings.fileFormName.isEmpty else {
                throw UploadError.invalidConfiguration(String(localized: "the form field for the file has no name", bundle: .module))
            }
            let fields = try settings.argumentNames.map { argument in
                let value = try Self.evaluateRequest(secret(SecretField.argument(argument), of: destination), in: context)
                prepared.values.insert(value)
                return (name: argument, value: value)
            }
            let written = try await MultipartBody.write(
                fields: fields, file: file, formName: settings.fileFormName, fileName: context.fileName,
                contentType: Self.mimeType(of: file), in: temporaryDirectory
            )
            prepared.request.setValue(written.contentType, forHTTPHeaderField: "Content-Type")
            return written.url
        }
    }

    private static func customResult(
        _ response: UploadResponse, settings: CustomHTTPSettings, name: String, requestValues: Set<String>
    ) throws -> UploadResult {
        let context = ShareXTemplate.Context(fileName: name, encodesFileName: true, response: response)
        guard (200..<300).contains(response.status) else {
            throw failure(status: response.status, message: errorMessage(from: settings.errorMessageTemplate, in: context))
        }
        func evaluated(_ source: String) throws -> String {
            guard !source.isEmpty else { return "" }
            do { return try ShareXTemplate(source, scope: .response).evaluate(context).trimmingCharacters(in: .whitespacesAndNewlines) }
            catch let error as ShareXTemplateError {
                // A template that cannot read the answer (it is not JSON) means no link, not a configuration error.
                Log.upload.error("Link template failed: \(String(describing: error), privacy: .public)")
                throw UploadError.linkMissing
            }
        }
        // An empty URL template means the whole answer is the link, as in ShareX.
        let linkText = settings.urlTemplate.isEmpty ? response.text.trimmingCharacters(in: .whitespacesAndNewlines) : try evaluated(settings.urlTemplate)
        let excluded = requestValues.subtracting(["", name])
        guard let link = shareURL(linkText, excluding: excluded) else { throw UploadError.linkMissing }
        return UploadResult(
            link: link,
            deletionURL: shareURL((try? evaluated(settings.deletionURLTemplate)) ?? "", excluding: excluded),
            thumbnailURL: shareURL((try? evaluated(settings.thumbnailURLTemplate)) ?? "", excluding: excluded),
            fileName: name
        )
    }

    private static func errorMessage(from source: String, in context: ShareXTemplate.Context) -> String? {
        guard !source.isEmpty, let template = try? ShareXTemplate(source, scope: .response),
              let text = try? template.evaluate(context), !text.isEmpty else { return nil }
        return text
    }

    private static func shareURL(_ text: String, excluding values: Set<String>) -> URL? {
        guard let url = UploadAddress.http(text), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !(parts.queryItems ?? []).contains(where: { $0.value.map(values.contains) == true }),
              !url.pathComponents.contains(where: values.contains),
              !(parts.fragment ?? "").split(whereSeparator: { "=&/?".contains($0) }).contains(where: { values.contains(String($0)) }) else { return nil }
        return url
    }
}
