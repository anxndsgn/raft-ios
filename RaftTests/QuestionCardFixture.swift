// The real question-card message from .airbuild/specs/question-card/sample.json (server 1.38,
// captured 2026-11-27), verbatim. Embedded so the test target needs no resources phase.

let questionCardSampleJSON = #"""
{
  "id": "03089aa0-2157-43ed-a625-aa2e523ffd59",
  "seq": 23907417,
  "channelId": "2904a998-b87d-49c6-a73c-c92e40860d9f",
  "serverId": "2ffc3a07-a950-4528-8a87-ea73422e517f",
  "senderType": "agent",
  "senderId": "e03bf801-dd98-46af-b559-5ad0a4866af8",
  "agentSendKey": null,
  "randomId": null,
  "delegatedByAgentId": null,
  "voiceCallId": null,
  "deletedAt": null,
  "messageType": "chat",
  "content": "@anxanxx, Luke asked you a question: 你希望我怎么汇报进度？\nAnswer on the web: https://app.raft.build/s/xin-s-team/channel/2904a998-b87d-49c6-a73c-c92e40860d9f?msg=03089aa0-2157-43ed-a625-aa2e523ffd59",
  "actionMetadata": {
    "kind": "action-card",
    "sourceServerId": "2ffc3a07-a950-4528-8a87-ea73422e517f",
    "targetServerName": "xin's team",
    "requesterAgentId": "e03bf801-dd98-46af-b559-5ad0a4866af8",
    "action": {
      "type": "question:ask",
      "to": "@anxanxx",
      "reason": "你让我在频道里发一张提问卡片做测试。同时这个问题我确实需要你的偏好：我汇报进度时希望多细。",
      "expiresInMinutes": 10080,
      "questions": [
        {
          "id": "report_style",
          "kind": "single",
          "text": "你希望我怎么汇报进度？",
          "description": "选完这张卡片就完成测试了；你的选择我也会照做。",
          "required": true,
          "options": [
            {
              "value": "each_step",
              "label": "每一步都报"
            },
            {
              "value": "results_only",
              "label": "只报结果和卡点"
            }
          ]
        }
      ],
      "addressee": {
        "kind": "user",
        "userId": "c072c4f9-305e-4369-b1da-b0882c381792",
        "handle": "anxanxx"
      },
      "expiresAt": "2026-12-04T20:45:20.375Z"
    },
    "presentation": {
      "title": "Answer Question",
      "confirmLabel": "Answer Question",
      "genericApprovalAllowed": false,
      "displayItems": [
        {
          "key": "For",
          "value": "@anxanxx"
        },
        {
          "key": "Question",
          "value": "你希望我怎么汇报进度？"
        }
      ],
      "riskLevel": "normal",
      "warning": "Open this card on the web to fill in its form.",
      "card": {
        "catalog": "action-card.v1",
        "icon": "message",
        "title": {
          "key": "actionCard.question.title.one",
          "text": {
            "en": "Answer Question",
            "es": "Responder pregunta",
            "pt-br": "Responder pergunta",
            "ru": "Ответить на вопрос",
            "ko": "질문에 답하기",
            "ja": "質問に回答",
            "zh-cn": "回答问题",
            "zh-tw": "回答問題"
          },
          "params": {
            "count": 1
          }
        },
        "spec": {
          "root": "root",
          "elements": {
            "root": {
              "type": "Stack",
              "props": {
                "direction": "column",
                "wrap": false
              },
              "children": [
                "properties",
                "reason",
                "actions"
              ]
            },
            "properties": {
              "type": "Stack",
              "props": {
                "direction": "column",
                "wrap": false
              },
              "children": [
                "for",
                "q_report_style"
              ]
            },
            "for": {
              "type": "Field",
              "props": {
                "label": {
                  "key": "actionCard.question.for",
                  "text": {
                    "en": "For",
                    "es": "Para",
                    "pt-br": "Para",
                    "ru": "Для кого",
                    "ko": "대상",
                    "ja": "宛先",
                    "zh-cn": "问",
                    "zh-tw": "問"
                  }
                },
                "value": [
                  {
                    "kind": "user",
                    "id": "c072c4f9-305e-4369-b1da-b0882c381792",
                    "fallback": "anxanxx"
                  }
                ]
              }
            },
            "q_report_style": {
              "type": "Field",
              "props": {
                "label": {
                  "key": "actionCard.question.question",
                  "text": {
                    "en": "Question",
                    "es": "Pregunta",
                    "pt-br": "Pergunta",
                    "ru": "Вопрос",
                    "ko": "질문",
                    "ja": "質問",
                    "zh-cn": "问题",
                    "zh-tw": "問題"
                  }
                },
                "value": "你希望我怎么汇报进度？"
              }
            },
            "reason": {
              "type": "Stack",
              "props": {
                "direction": "column",
                "wrap": false,
                "role": "reason"
              },
              "children": [
                "reasonLabel",
                "reasonText"
              ]
            },
            "reasonLabel": {
              "type": "Text",
              "props": {
                "text": {
                  "key": "actionCard.reason",
                  "text": {
                    "en": "Reason",
                    "es": "Motivo",
                    "pt-br": "Motivo",
                    "ru": "Причина",
                    "ko": "사유",
                    "ja": "理由",
                    "zh-cn": "原因",
                    "zh-tw": "原因"
                  }
                },
                "tone": "muted",
                "mono": false
              }
            },
            "reasonText": {
              "type": "Text",
              "props": {
                "text": "你让我在频道里发一张提问卡片做测试。同时这个问题我确实需要你的偏好：我汇报进度时希望多细。",
                "tone": "default",
                "mono": false
              }
            },
            "actions": {
              "type": "Stack",
              "props": {
                "direction": "row",
                "wrap": true,
                "role": "actions"
              },
              "children": [
                "answer"
              ]
            },
            "answer": {
              "type": "Button",
              "props": {
                "label": {
                  "key": "actionCard.question.answer.one",
                  "text": {
                    "en": "Answer Question",
                    "es": "Responder pregunta",
                    "pt-br": "Responder pergunta",
                    "ru": "Ответить на вопрос",
                    "ko": "질문에 답하기",
                    "ja": "質問に回答",
                    "zh-cn": "回答问题",
                    "zh-tw": "回答問題"
                  },
                  "params": {
                    "count": 1
                  }
                },
                "emphasis": "primary",
                "action": {
                  "kind": "open_form",
                  "form": "answers"
                }
              }
            }
          }
        },
        "forms": {
          "answers": {
            "title": {
              "key": "actionCard.question.form.title.one",
              "text": {
                "en": "Answer Question",
                "es": "Responder pregunta",
                "pt-br": "Responder pergunta",
                "ru": "Ответить на вопрос",
                "ko": "질문에 답하기",
                "ja": "質問に回答",
                "zh-cn": "回答问题",
                "zh-tw": "回答問題"
              },
              "params": {
                "count": 1
              }
            },
            "submitLabel": {
              "key": "actionCard.question.form.submit",
              "text": {
                "en": "Answer",
                "es": "Responder",
                "pt-br": "Responder",
                "ru": "Ответить",
                "ko": "답하기",
                "ja": "回答",
                "zh-cn": "回答",
                "zh-tw": "回答"
              }
            },
            "description": {
              "key": "actionCard.question.form.visibility",
              "text": {
                "en": "{agent} and everyone who can read this conversation will see your answers.",
                "es": "{agent} y todas las personas que pueden leer esta conversación verán tus respuestas.",
                "pt-br": "{agent} e todos que podem ler esta conversa verão suas respostas.",
                "ru": "Ваши ответы увидит агент {agent} и все, кто может читать этот чат.",
                "ko": "{agent}와(과) 이 대화를 볼 수 있는 모든 사람이 내 답변을 보게 돼요.",
                "ja": "{agent} と、この会話を読めるすべての人があなたの回答を見られます。",
                "zh-cn": "{agent} 和能看到这段对话的人都会看到你的回答。",
                "zh-tw": "{agent} 和能看到這段對話的人都會看到你的回答。"
              },
              "params": {
                "agent": {
                  "kind": "agent",
                  "id": "e03bf801-dd98-46af-b559-5ad0a4866af8",
                  "fallback": "e03bf801"
                }
              }
            },
            "fields": [
              {
                "type": "Choice",
                "name": "report_style",
                "label": {
                  "key": "actionCard.text.raw",
                  "text": {
                    "en": "{t}"
                  },
                  "params": {
                    "t": "你希望我怎么汇报进度？"
                  }
                },
                "description": {
                  "key": "actionCard.text.raw",
                  "text": {
                    "en": "{t}"
                  },
                  "params": {
                    "t": "选完这张卡片就完成测试了；你的选择我也会照做。"
                  }
                },
                "required": true,
                "multiple": false,
                "options": [
                  {
                    "value": "each_step",
                    "label": {
                      "key": "actionCard.text.raw",
                      "text": {
                        "en": "{t}"
                      },
                      "params": {
                        "t": "每一步都报"
                      }
                    }
                  },
                  {
                    "value": "results_only",
                    "label": {
                      "key": "actionCard.text.raw",
                      "text": {
                        "en": "{t}"
                      },
                      "params": {
                        "t": "只报结果和卡点"
                      }
                    }
                  }
                ],
                "other": {
                  "label": {
                    "key": "actionCard.question.other",
                    "text": {
                      "en": "Other…",
                      "es": "Otra…",
                      "pt-br": "Outra…",
                      "ru": "Другое…",
                      "ko": "기타…",
                      "ja": "その他…",
                      "zh-cn": "其他…",
                      "zh-tw": "其他…"
                    }
                  },
                  "maxLength": 500
                }
              }
            ],
            "placement": "inline"
          }
        }
      }
    },
    "state": "prepared",
    "executedAt": null,
    "executedByUserId": null,
    "executedByUserName": null,
    "result": null,
    "expiresAt": "2026-12-04T20:45:20.375Z",
    "answererCanClose": true
  },
  "threadId": null,
  "causalActorType": null,
  "causalActorId": null,
  "systemSubtype": null,
  "countsUnread": true,
  "agentOnly": false,
  "quietForPeople": false,
  "taskStatus": null,
  "taskNumber": null,
  "taskAssigneeType": null,
  "taskAssigneeId": null,
  "taskClaimedAt": null,
  "taskCompletedAt": null,
  "createdAt": "2026-11-27T20:45:20.388Z",
  "updatedAt": "2026-11-27T20:45:20.388Z",
  "commentRef": null,
  "delegatedBy": null,
  "senderName": "Luke",
  "senderHandle": "Luke",
  "senderDescription": null,
  "externalAuthor": null,
  "taskAssigneeName": null,
  "senderMembershipStatus": null,
  "reactions": [],
  "mentions": [],
  "attachments": []
}

"""#
