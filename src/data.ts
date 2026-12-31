import type { SiteContent } from '@/types';

export const fallbackContent: SiteContent = {
  home: {
    hero_eyebrow: 'A quiet space for honest reflection',
    hero_heading: 'Find clarity within.',
    hero_intro: 'Taroha offers thoughtful tarot readings for the moments when you want to listen more closely to yourself.',
    about_heading: 'A little more light for the road ahead',
    about_body: 'Every reading is an invitation to pause, notice what is already unfolding, and meet your next step with more intention.',
    founder_preview: 'Taroha is held with warmth, curiosity and respect for your own inner knowing.',
  },
  about: {
    heading: 'A softer way to seek clarity',
    body: 'Taroha is a premium, personal tarot studio created for reflective conversations. Readings are offered with care, clear communication and space for your own agency.',
    principles: ['Clarity without certainty', 'Reflection before reaction', 'Guidance that returns you to yourself'],
  },
  founder: {
    name: 'Tejasri Pulla',
    intro: 'This space will hold a warm introduction from the founder and reader behind Taroha.',
    story: 'Share the story behind Taroha here when you are ready.',
    journey: 'Share your personal journey with tarot here.',
    philosophy: 'Share your reading philosophy here.',
    expect: 'Expect a comfortable, respectful reading shaped around the format you choose.',
    message: 'A personal message from the founder will appear here.',
    portrait: '/images/taroha-reader.jpeg',
  },
  policies: { items: ['All bookings are subject to availability and manual approval.', 'Payment must be completed and verified before a booking is confirmed.', 'Live call sessions last 15 minutes.', 'Rescheduling requests require admin approval.', 'Confirmed bookings cannot be cancelled directly by customers.', 'Follow-up questions are available only when purchased as an add-on.', 'Reading delivery timelines will be communicated clearly.', 'Tarot readings are for personal reflection and guidance, not professional medical, financial or legal advice.'] },
  footer: { intro: 'Thoughtful tarot readings for the moments that ask you to come back to yourself.', copyright: '© 2026 Taroha. All rights reserved.' },
};
