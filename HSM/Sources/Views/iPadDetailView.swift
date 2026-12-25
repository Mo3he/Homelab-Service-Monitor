import SwiftUI

/// The details of a service in the middle column of the iPad and Mac window.
/// Unlike ServiceDetailView it has no Done button.
struct iPadDetailView: View {
    let serviceID: UUID
    @ObservedObject var vm: HomeViewModel
    @ObservedObject private var live = LiveDataStore.shared

    @State private var editingService: Service?

    var body: some View {
        if let service = vm.services.first(where: { $0.id == serviceID }) {
            ServiceDetailContent(service: service, vm: vm)
                .id(serviceID)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if let url = live.addressInUse(of: service).url {
                            Link(destination: url) { Label("Open in Browser", systemImage: "safari") }
                        }
                        Button { editingService = service } label: { Label("Edit", systemImage: "pencil") }
                        Button { Task { await vm.checkAndFetch(service) } } label: {
                            if live.checkingIDs.contains(serviceID) {
                                ProgressView().scaleEffect(0.8)
                            } else {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                        }
                    }
                }
                .sheet(item: $editingService) { svc in
                    AddServiceView(existing: svc) { vm.updateService($0) }
                }
        }
    }
}
