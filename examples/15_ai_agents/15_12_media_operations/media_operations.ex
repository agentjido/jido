defmodule Jido.Examples.AI.MediaOperations do
  @moduledoc "Runs image, OCR, speech, transcription, and video as normal Flow work."

  use Jido.Flow,
    name: "examples_ai_media_operations",
    schema:
      Zoi.object(
        %{
          document: Zoi.string(),
          model: Zoi.string() |> Zoi.min(1),
          prompt: Zoi.string() |> Zoi.min(1)
        },
        unrecognized_keys: :preserve
      ),
    output_schema:
      Zoi.object(
        %{
          image: Zoi.map(unrecognized_keys: :preserve),
          ocr: Zoi.map(unrecognized_keys: :preserve),
          speech: Zoi.map(unrecognized_keys: :preserve),
          video: Zoi.map(unrecognized_keys: :preserve)
        },
        unrecognized_keys: :preserve
      )

  flow do
    step "image",
      action: Jido.Examples.AI.MediaOperations.GenerateImage,
      params: %{model: input(:model), prompt: input(:prompt)}

    step "ocr",
      action: Jido.Examples.AI.MediaOperations.ReadDocument,
      params: %{document: input(:document), model: input(:model)}

    step "speech",
      action: Jido.Examples.AI.MediaOperations.SpeechRoundTrip,
      params: %{model: input(:model), text: input(:prompt)}

    step "video",
      action: Jido.Examples.AI.MediaOperations.GenerateVideo,
      params: %{model: input(:model), prompt: input(:prompt)}

    step "collect",
         values <- %{
           image: result("image"),
           ocr: result("ocr"),
           speech: result("speech"),
           video: result("video")
         } do
      {:ok, values}
    end

    output result("collect")
  end
end
