import Foundation
import HealthKit

enum HealthMetric: String, CaseIterable, Identifiable, Sendable {
    case sleepAnalysis = "Sleep Analysis"
    case heartRate = "Heart Rate"
    case restingHeartRate = "Resting Heart Rate"
    case heartRateVariability = "Heart Rate Variability"
    case heartRateVariabilityRMSSD = "HRV (RMSSD)"
    case walkingHeartRate = "Walking Heart Rate"
    case bloodOxygen = "Blood Oxygen"
    case sleepingWristTemperature = "Sleeping Wrist Temperature"
    case respiratoryRate = "Respiratory Rate"
    case steps = "Steps"
    case activeEnergy = "Active Energy"
    case exerciseMinutes = "Exercise Minutes"
    case workouts = "Workouts"
    case mindfulMinutes = "Mindful Minutes"
    
    var id: String { rawValue }
    
    var sampleType: HKSampleType {
        switch self {
        case .sleepAnalysis:
            return HKCategoryType(.sleepAnalysis)
        case .heartRate:
            return HKQuantityType(.heartRate)
        case .restingHeartRate:
            return HKQuantityType(.restingHeartRate)
        case .heartRateVariability:
            return HKQuantityType(.heartRateVariabilitySDNN)
        case .heartRateVariabilityRMSSD:
            return HKQuantityType(.heartRateVariabilityRMSSD)
        case .walkingHeartRate:
            return HKQuantityType(.walkingHeartRateAverage)
        case .bloodOxygen:
            return HKQuantityType(.oxygenSaturation)
        case .sleepingWristTemperature:
            return HKQuantityType(.appleSleepingWristTemperature)
        case .respiratoryRate:
            return HKQuantityType(.respiratoryRate)
        case .steps:
            return HKQuantityType(.stepCount)
        case .activeEnergy:
            return HKQuantityType(.activeEnergyBurned)
        case .exerciseMinutes:
            return HKQuantityType(.appleExerciseTime)
        case .workouts:
            return HKWorkoutType.workoutType()
        case .mindfulMinutes:
            return HKCategoryType(.mindfulSession)
        }
    }
    
    var sfSymbol: String {
        switch self {
        case .sleepAnalysis: return "bed.double.fill"
        case .heartRate: return "heart.fill"
        case .restingHeartRate: return "heart.circle.fill"
        case .heartRateVariability, .heartRateVariabilityRMSSD: return "waveform.path.ecg"
        case .walkingHeartRate: return "figure.walk"
        case .bloodOxygen: return "lungs.fill"
        case .sleepingWristTemperature: return "thermometer.medium"
        case .respiratoryRate: return "wind"
        case .steps: return "figure.walk.motion"
        case .activeEnergy: return "flame.fill"
        case .exerciseMinutes: return "figure.run"
        case .workouts: return "sportscourt.fill"
        case .mindfulMinutes: return "brain.head.profile"
        }
    }
}
