//
//  ContentView.swift
//  AIFashionStylist
//
//  Created by Roshan Karn on 18/09/25.
//

import SwiftUI
import PhotosUI
import Supabase
import Foundation


// MARK: - Data Models
struct ClothingItem: Identifiable, Codable {
    let id: UUID
    let user_id: String
    let imageUrl: String
    let description: String
    let itemType: String
    let dateAdded: Date
    
    enum CodingKeys: String, CodingKey {
        case id
        case user_id
        case imageUrl
        case description
        case itemType
        case dateAdded
    }
}

struct RecommendedOutfit: Codable {
    let topId: String?
    let bottomId: String?
    let shoesId: String?
    let reasoning: String?
    
    enum CodingKeys: String, CodingKey {
        case topId
        case bottomId
        case shoesId
        case reasoning
    }
}

// MARK: - View Model
@Observable
final class AppViewModel {
    
    // MARK: - Supabase & Gemini Setup
    private let supabaseUrl = URL(string: "https://xdjpxejeuqoepfblvfzu.supabase.co")!
    private let supabaseKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InhkanB4ZWpldXFvZXBmYmx2Znp1Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NTgyMTMzOTIsImV4cCI6MjA3Mzc4OTM5Mn0.vuIBHlsh9MSppph92RKc5khYOpfg6asrWUZsfy2j_QY"
    private var supabase: SupabaseClient
    
    private let geminiAPIKey = "AIzaSyBMqUHHZokYPRvM2R_Zi4tDv-tZw81zcjc"
    
    // MARK: - State Properties
    @ObservationIgnored private var userId: String?
    var loadedWardrobe: [ClothingItem] = []
    
    var selectedImages: [PhotosPickerItem] = []
    var isLoading: Bool = false
    var statusMessage: String = "Select images of your clothing to build your digital wardrobe."
    var recommendations: [String] = []
    
    // Recommendation-specific state
    var selectedSkinTone: SkinTone = .neutral
    var recommendedOutfit: RecommendedOutfit?
    
    // MARK: - Initialization
    init() {
        self.supabase = SupabaseClient(supabaseURL: supabaseUrl, supabaseKey: supabaseKey)
        Task {
            self.userId = "test-user-123"
            await fetchWardrobe()
        }
    }
    
    // MARK: - Core Functions
    func processSelectedImages() async {
        guard let userId = self.userId, !selectedImages.isEmpty else { return }
        
        isLoading = true
        statusMessage = "Analyzing your wardrobe..."
        recommendations = []
        
        for item in selectedImages {
            do {
                if let data = try await item.loadTransferable(type: Data.self), let uiImage = UIImage(data: data) {
                    let fileName = "\(UUID().uuidString).jpeg"
                    let storagePath = "wardrobe/\(userId)/\(fileName)"
                    let imageCompressionData = uiImage.jpegData(compressionQuality: 0.8) ?? data
                    
                    _ = try await supabase.storage
                        .from("wardrobe")
                        .upload(path: storagePath, file: imageCompressionData, options: FileOptions(contentType: "image/jpeg"))
                    
                    let publicUrl = try? supabase.storage
                        .from("wardrobe")
                        .getPublicURL(path: storagePath)
                        .absoluteString
                    
                    let result = try await getGeminiAnalysis(with: imageCompressionData.base64EncodedString())
                    
                    let newItem = ClothingItem(
                        id: UUID(),
                        user_id: userId,
                        imageUrl: publicUrl ?? "",
                        description: result.description,
                        itemType: result.itemType,
                        dateAdded: Date()
                    )
                    
                    _ = try await supabase.from("wardrobe")
                        .insert(newItem, returning: .representation)
                        .execute()
                }
            } catch {
                print("Error processing image: \(error)")
                statusMessage = "An error occurred: \(error.localizedDescription)"
            }
        }
        
        isLoading = false
        await fetchWardrobe()
    }
    
    func getGeminiAnalysis(with imageData: String) async throws -> (description: String, itemType: String) {
        let modelID = "gemini-2.5-flash"
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(modelID):generateContent?key=\(geminiAPIKey)"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        
        let systemPrompt = """
            You are a clothing analysis assistant. Your task is to analyze an image of a single clothing item and provide a structured JSON response.
            The JSON object should contain two properties:
            - "description": a detailed description of the clothing item, including its color, style, and any notable features.
            - "itemType": a single word that categorizes the item. Use only one of the following categories: "top", "bottom", "shoes", or "outerwear". If the item does not fit any category, use "accessory".
            The entire response must be a single, valid JSON object.
        """
        
        let payload: [String: Any] = [
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "contents": [
                [
                    "parts": [
                        ["text": "Analyze the following clothing item:"],
                        ["inlineData": ["mimeType": "image/jpeg", "data": imageData]]
                    ]
                ]
            ],
            "generationConfig": [
                "responseMimeType": "application/json"
            ]
        ]
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        
        let (data, _) = try await URLSession.shared.data(for: request)
        
        guard let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let firstCandidate = candidates.first,
              let content = firstCandidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let firstPart = parts.first,
              let text = firstPart["text"] as? String,
              let responseData = text.data(using: .utf8),
              let jsonResponse = try JSONSerialization.jsonObject(with: responseData, options: []) as? [String: Any],
              let description = jsonResponse["description"] as? String,
              let itemType = jsonResponse["itemType"] as? String else {
            
            print("Received raw response: \(String(data: data, encoding: .utf8) ?? "Invalid data")")
            throw URLError(.cannotParseResponse)
        }
        
        return (description: description, itemType: itemType)
    }
    
    func fetchWardrobe() async {
        guard let userId = self.userId else { return }
        
        do {
            let fetchedItems: [ClothingItem] = try await supabase.from("wardrobe")
                .select()
                .eq("user_id", value: userId)
                .order("dateAdded", ascending: false)
                .execute()
                .value
            
            self.loadedWardrobe = fetchedItems
            statusMessage = "You have \(loadedWardrobe.count) items in your wardrobe. Ready to get a recommendation!"
        } catch {
            print("Failed to fetch wardrobe: \(error)")
        }
    }
    
    // MARK: - Recommendation Logic
    func generateOutfitRecommendation() async {
        guard let userId = self.userId else {
            statusMessage = "Please upload at least one top, one bottom, and one pair of shoes to get a recommendation."
            return
        }
        
        isLoading = true
        statusMessage = "Generating a new outfit..."
        
        let tops = loadedWardrobe.filter { $0.itemType.lowercased() == "top" }
        let bottoms = loadedWardrobe.filter { $0.itemType.lowercased() == "bottom" }
        let shoes = loadedWardrobe.filter { $0.itemType.lowercased() == "shoes" }
        
        guard !tops.isEmpty && !bottoms.isEmpty && !shoes.isEmpty else {
            statusMessage = "Please upload at least one top, one bottom, and one pair of shoes to get a recommendation."
            isLoading = false
            return
        }
        
        let topDescriptions = tops.map { ["id": $0.id.uuidString, "description": $0.description] }
        let bottomDescriptions = bottoms.map { ["id": $0.id.uuidString, "description": $0.description] }
        let shoesDescriptions = shoes.map { ["id": $0.id.uuidString, "description": $0.description] }
        
        let promptText = """
        You are a personal stylist. I have the following clothing items in my wardrobe. My skin tone is \(selectedSkinTone.rawValue). Please recommend a complete outfit by selecting one top, one bottom, and one pair of shoes that are a great match for my skin tone. Provide your recommendation as a single JSON object.
        
        Available tops: \(topDescriptions)
        Available bottoms: \(bottomDescriptions)
        Available shoes: \(shoesDescriptions)
        """
        
        do {
            let urlString = "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=\(geminiAPIKey)"
            guard let url = URL(string: urlString) else { throw URLError(.badURL) }
            
            let payload: [String: Any] = [
                "contents": [
                    [ "parts": [ ["text": promptText] ] ]
                ],
                "generationConfig": [
                    "responseMimeType": "application/json",
                    "responseSchema": [
                        "type": "OBJECT",
                        "properties": [
                            "topId": ["type": "STRING"],
                            "bottomId": ["type": "STRING"],
                            "shoesId": ["type": "STRING"],
                            "reasoning": ["type": "STRING"]
                        ]
                    ]
                ]
            ]
            
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.addValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            
            let (data, _) = try await URLSession.shared.data(for: request)
            
            if let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
               let candidates = json["candidates"] as? [[String: Any]],
               let firstCandidate = candidates.first,
               let content = firstCandidate["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]],
               let firstPart = parts.first,
               let text = firstPart["text"] as? String {
                let responseData = text.data(using: .utf8)!
                
                // Use JSONDecoder to parse the entire object
                let decoder = JSONDecoder()
                let decodedOutfit = try decoder.decode(RecommendedOutfit.self, from: responseData)
                
                self.recommendedOutfit = decodedOutfit
                self.statusMessage = decodedOutfit.reasoning ?? "Outfit recommended successfully!"
            }
        } catch {
            print("Failed to generate recommendation: \(error)")
            statusMessage = "Failed to generate recommendation. Please try again."
        }
        
        isLoading = false
    }
}

// MARK: - Enums
enum SkinTone: String, CaseIterable, Identifiable {
    case cool, warm, neutral
    var id: String { self.rawValue }
    
    var name: String {
        switch self {
        case .cool: "Cool"
        case .warm: "Warm"
        case .neutral: "Neutral"
        }
    }
}

// MARK: - SwiftUI Views
struct ContentView: View {
    @State private var viewModel = AppViewModel()
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("AI Wardrobe Assistant")
                    .font(.largeTitle)
                    .fontWeight(.bold)
                    .foregroundStyle(.gray)
                
                Text(viewModel.statusMessage)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                
                if viewModel.isLoading {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                }
                
                PhotosPicker(selection: $viewModel.selectedImages, matching: .images) {
                    Label("Add Clothing", systemImage: "plus.circle.fill")
                        .font(.headline)
                        .padding()
                        .background(.gray)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
                .onChange(of: viewModel.selectedImages) { _, _ in
                    Task {
                        await viewModel.processSelectedImages()
                    }
                }
                
                Spacer()
                
                // Navigation links to other views
                VStack(spacing: 10) {
                    NavigationLink(destination: WardrobeView(viewModel: viewModel)) {
                        Label("View My Wardrobe", systemImage: "bag.fill")
                            .font(.headline)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(Color.blue)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    
                    NavigationLink(destination: RecommendationView(viewModel: viewModel)) {
                        Label("Get an Outfit Recommendation", systemImage: "wand.and.stars")
                            .font(.headline)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(Color.green)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal)
            }
            .padding()
        }
    }
}

struct WardrobeView: View {
    @Bindable var viewModel: AppViewModel
    
    let columns = [GridItem(.adaptive(minimum: 100))]
    
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(viewModel.loadedWardrobe) { item in
                    VStack {
                        AsyncImage(url: URL(string: item.imageUrl)) { phase in
                            switch phase {
                            case .empty:
                                ProgressView()
                            case .success(let image):
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 100, height: 100)
                            case .failure:
                                Image(systemName: "photo")
                                    .frame(width: 100, height: 100)
                                    .foregroundStyle(.gray)
                            @unknown default:
                                EmptyView()
                            }
                        }
                        .cornerRadius(10)
                        
                        Text(item.itemType.capitalized)
                            .font(.caption)
                            .fontWeight(.bold)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("My Wardrobe")
    }
}

struct RecommendationView: View {
    @Bindable var viewModel: AppViewModel
    
    var body: some View {
        VStack(spacing: 20) {
            Picker("Skin Tone", selection: $viewModel.selectedSkinTone) {
                ForEach(SkinTone.allCases) { tone in
                    Text(tone.name).tag(tone)
                }
            }
            .pickerStyle(.segmented)
            .padding()
            
            Button("Generate Outfit") {
                Task {
                    await viewModel.generateOutfitRecommendation()
                }
            }
            .font(.headline)
            .padding()
            .frame(maxWidth: .infinity)
            .background(Color.purple)
            .foregroundStyle(.white)
            .clipShape(Capsule())
            .disabled(viewModel.isLoading)
            
            if viewModel.isLoading {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
            }
            
            if let outfit = viewModel.recommendedOutfit {
                VStack(spacing: 30) {
                    Text("Your Recommended Outfit")
                        .font(.title2)
                        .fontWeight(.bold)
                    
                    // Display the recommended top
                    if let top = viewModel.loadedWardrobe.first(where: { $0.id.uuidString == outfit.topId }) {
                        OutfitItemView(item: top)
                    }
                    
                    // Display the recommended bottom
                    if let bottom = viewModel.loadedWardrobe.first(where: { $0.id.uuidString == outfit.bottomId }) {
                        OutfitItemView(item: bottom)
                    }
                    
                    // Display the recommended shoes
                    if let shoes = viewModel.loadedWardrobe.first(where: { $0.id.uuidString == outfit.shoesId }) {
                        OutfitItemView(item: shoes)
                    }
                }
                .padding()
                .background(Color(.systemGray6))
                .cornerRadius(15)
                .shadow(radius: 5)
                
                Text(viewModel.statusMessage)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.top)
            }
            
            Spacer()
        }
        .navigationTitle("Recommendations")
        .padding()
    }
}

struct OutfitItemView: View {
    let item: ClothingItem
    
    var body: some View {
        HStack {
            AsyncImage(url: URL(string: item.imageUrl)) { phase in
                switch phase {
                case .empty:
                    ProgressView()
                        .frame(width: 80, height: 80)
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 80, height: 80)
                        .cornerRadius(10)
                case .failure:
                    Image(systemName: "photo")
                        .frame(width: 80, height: 80)
                        .foregroundStyle(.gray)
                @unknown default:
                    EmptyView()
                }
            }
            VStack(alignment: .leading) {
                Text(item.itemType.capitalized)
                    .font(.headline)
                    .fontWeight(.bold)
                Text(item.description)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
    }
}

// Simple preview for development
#Preview {
    ContentView()
}
