BEGIN;

INSERT INTO public.website_content (key, value, published)
VALUES (
  'founder',
  jsonb_build_object(
    'name', 'Tejasri Pulla',
    'intro', $intro$Hi, I'm Tejasri, the founder and reader behind Taroha.

I've always been curious about the stories we carry, the choices we make, and the little moments that shape our lives. Tarot became a way for me to explore those questions with more intention, reflection, and openness.

Through Taroha, I hope to create a space where you can pause, reconnect with yourself, explore your thoughts, and look at situations from a fresh perspective.$intro$,
    'story', $story$Taroha began with a simple thought: sometimes, all we need is a moment to pause, reflect, and see things differently.

What started as a personal interest in tarot slowly grew into a space where I could share that experience with others.

I wanted to create something that felt personal, welcoming, and meaningful — a place where people could explore their questions without feeling judged or rushed.

Today, Taroha is that space. A little corner for reflection, self-discovery, and finding your own way forward.$story$,
    'journey', $journey$My journey with tarot started with curiosity — wanting to understand the symbolism behind the cards and the different perspectives they could offer.

As I spent more time learning and exploring, I began to appreciate tarot not just as a collection of cards, but as a tool for reflection, intuition, and self-awareness.

Every reading has taught me something about how differently we experience life, and how valuable it can be to take a step back and look at things with a fresh perspective.

That curiosity continues to be at the heart of every reading I do.$journey$,
    'philosophy', $philosophy$I believe tarot should be a space for clarity, not fear; reflection, not dependency; and guidance, not rigid predictions.

My approach is intuitive, thoughtful, and grounded. I focus on understanding your questions, exploring the themes that come through the cards, and helping you consider different perspectives.

I don't believe a reading should decide your future for you. Your choices, actions, and free will always matter.

Every person and every question deserves patience, respect, and honesty. That's the energy I hope to bring into every Taroha reading.$philosophy$,
    'expect', $expect$Whether you're navigating love, career, relationships, or simply seeking clarity, every reading is approached with care, honesty, and an open mind.$expect$,
    'message', 'With warmth, curiosity & care.'
  ),
  true
)
ON CONFLICT (key) DO UPDATE SET
  value = COALESCE(public.website_content.value, '{}'::jsonb) || EXCLUDED.value,
  published = true,
  updated_at = now();

COMMIT;
