package com.pspdfkit.react.helper

import android.util.Log
import com.pspdfkit.LicenseFeature
import com.pspdfkit.Nutrient
import com.pspdfkit.annotations.Annotation
import com.pspdfkit.annotations.AnnotationType
import com.pspdfkit.annotations.WidgetAnnotation
import org.json.JSONObject

object AnnotationUtils {
    @JvmStatic
    fun processAnnotation(annotation: Annotation): Map<String, Any> {
        return try {
            val instantJson = JSONObject(annotation.toInstantJson())
            val annotationMap = JsonUtilities.jsonObjectToMap(instantJson)
            // Keeping the uuid and isRequired props for backwards compatibility
            annotationMap["uuid"] = annotation.uuid
            addMeasurementInfo(annotation, annotationMap)
            if (annotation.type == AnnotationType.WIDGET) {
                val widgetAnnotation: WidgetAnnotation = annotation as WidgetAnnotation
                widgetAnnotation.formElement?.let { formElement ->
                    annotationMap["formElement"] = FormUtils.formElementToJSON(formElement)
                    annotationMap["isRequired"] = widgetAnnotation.formElement?.isRequired
                }
            }
            annotationMap
        } catch (e: Exception) {
            e.printStackTrace()
            emptyMap()
        }
    }

    /**
     * Adds the unrounded `measurementValue` and the `measurementLabel`, which Instant JSON doesn't include.
     * On Android, the label is the annotation's contents, not a label formatted from the value as on iOS.
     * Reading `measurementInfo` throws without the measurement tools license, even for non-measurement annotations.
     */
    @JvmStatic
    fun addMeasurementInfo(annotation: Annotation, annotationMap: MutableMap<String, Any>) {
        if (!annotation.isMeasurement || !Nutrient.getLicenseFeatures().contains(LicenseFeature.MEASUREMENT_TOOLS)) {
            return
        }
        // Thrown when the measurement can't be calculated, e.g. without a precision. Skip only these two fields:
        // processAnnotation would otherwise return an empty map and the annotation would be dropped.
        val measurementInfo = try {
            annotation.measurementInfo
        } catch (e: IllegalStateException) {
            Log.w("AnnotationUtils", "Couldn't read the measurement info of annotation ${annotation.uuid}", e)
            null
        } ?: return
        annotationMap["measurementValue"] = measurementInfo.value.toDouble()
        measurementInfo.label?.let { annotationMap["measurementLabel"] = it }
    }
}
